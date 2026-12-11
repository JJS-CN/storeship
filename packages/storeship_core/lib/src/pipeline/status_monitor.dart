import 'dart:async';

import '../channels/channel_registry.dart';
import '../domain/online_status.dart';
import '../domain/project_config.dart';
import '../storage/project_repository.dart';
import 'status_service.dart';

/// Describes a meaningful status transition on a single market channel.
class ChannelStatusDiff {
  const ChannelStatusDiff({
    required this.channelId,
    required this.displayName,
    required this.previousStatus,
    required this.currentStatus,
    this.versionName = '',
    this.versionCode = 0,
    this.onShelfVersionName = '',
    this.onShelfVersionCode = 0,
    this.message = '',
  });

  final String channelId;
  final String displayName;
  final AuditStatus previousStatus;
  final AuditStatus currentStatus;
  final String versionName;
  final int versionCode;
  final String onShelfVersionName;
  final int onShelfVersionCode;
  final String message;

  bool get isAlert =>
      currentStatus == AuditStatus.rejected ||
      currentStatus == AuditStatus.offShelf;

  bool get isApproved => currentStatus == AuditStatus.approved;

  String get displayVersion {
    if (versionName.isNotEmpty) return 'v$versionName';
    if (onShelfVersionName.isNotEmpty) return 'v$onShelfVersionName';
    if (versionCode > 0) return 'code $versionCode';
    if (onShelfVersionCode > 0) return 'code $onShelfVersionCode';
    return '';
  }

  static String statusLabel(AuditStatus status) => switch (status) {
        AuditStatus.approved => '已上架',
        AuditStatus.auditing => '审核中',
        AuditStatus.rejected => '已驳回',
        AuditStatus.offShelf => '已下架/冻结',
        AuditStatus.unknown => '未知',
      };
}

/// Aggregated status change report for a single project after a polling round.
///
/// Designed as a structured payload so any [StatusChangeNotifier] (local OS
/// notification, DingTalk robot, interactive card, etc.) can render rich
/// summaries without re-implementing diffing or progress aggregation.
class ProjectStatusChangeReport {
  const ProjectStatusChangeReport({
    required this.project,
    required this.diffs,
    required this.currentStatuses,
    required this.monitoredChannelIds,
    required this.checkedAt,
  });

  final ProjectConfig project;
  final List<ChannelStatusDiff> diffs;
  final Map<String, OnlineStatusSnapshot> currentStatuses;
  final List<String> monitoredChannelIds;
  final DateTime checkedAt;

  bool get hasChanges => diffs.isNotEmpty;

  bool get hasAlert => diffs.any((d) => d.isAlert);

  int get totalChannels => monitoredChannelIds.length;

  int get approvedCount => monitoredChannelIds.where((id) {
        final st = currentStatuses[id];
        return st != null &&
            st.queryState == QueryState.success &&
            st.auditStatus == AuditStatus.approved;
      }).length;

  int get auditingCount => monitoredChannelIds.where((id) {
        final st = currentStatuses[id];
        return st != null &&
            st.queryState == QueryState.success &&
            st.auditStatus == AuditStatus.auditing;
      }).length;

  int get alertCount => monitoredChannelIds.where((id) {
        final st = currentStatuses[id];
        return st != null &&
            st.queryState == QueryState.success &&
            (st.auditStatus == AuditStatus.rejected ||
                st.auditStatus == AuditStatus.offShelf);
      }).length;

  /// `true` when every monitored market channel for this project is now
  /// approved/on-shelf and at least one channel transitioned in this round.
  bool get allApproved =>
      totalChannels > 0 &&
      approvedCount == totalChannels &&
      diffs.any((d) => d.isApproved);

  /// `true` when this report represents a milestone or alert (all channels
  /// approved, or any channel rejected/off-shelf).
  bool get isImportant => allApproved || hasAlert;

  String get title {
    final name = project.name.isEmpty ? project.packageName : project.name;
    if (hasAlert) {
      return '$name · 审核异常提醒';
    }
    if (allApproved) {
      return '$name · 全部渠道审核通过 ($approvedCount/$totalChannels)';
    }
    return '$name · 渠道状态更新 ($approvedCount/$totalChannels 已上架)';
  }

  String get summaryBody {
    final lines = <String>[
      for (final d in diffs)
        '${d.displayName}：${ChannelStatusDiff.statusLabel(d.previousStatus)} → '
            '${ChannelStatusDiff.statusLabel(d.currentStatus)}'
            '${d.displayVersion.isNotEmpty ? " (${d.displayVersion})" : ""}'
            '${d.isAlert && d.message.isNotEmpty ? " - ${d.message}" : ""}',
    ];
    if (allApproved) {
      lines.add('全部 $totalChannels 个渠道均已上架');
    } else if (auditingCount > 0) {
      lines.add('当前进度：已上架 $approvedCount · 审核中 $auditingCount');
    }
    return lines.join('\n');
  }

  /// Concise Markdown body suitable for DingTalk custom robots. Always includes
  /// `StoreShip` so users can simply add `StoreShip` as a DingTalk keyword.
  String toMarkdown() {
    final name = project.name.isEmpty ? project.packageName : project.name;
    final header = hasAlert
        ? '### ⚠️ [StoreShip] $name · 审核异常提醒'
        : allApproved
            ? '### 🎉 [StoreShip] $name · 全部渠道审核通过 ($approvedCount/$totalChannels)'
            : '### 📢 [StoreShip] $name · 渠道状态更新 ($approvedCount/$totalChannels 已上架)';

    final buf = StringBuffer()
      ..writeln(header)
      ..writeln();
    if (project.packageName.isNotEmpty) {
      buf.writeln('> 包名：`${project.packageName}`');
      buf.writeln();
    }
    for (final d in diffs) {
      final ver = d.displayVersion.isNotEmpty ? ' (${d.displayVersion})' : '';
      final reason = d.isAlert && d.message.isNotEmpty ? '：${d.message}' : '';
      buf.writeln(
        '- **${d.displayName}**：${ChannelStatusDiff.statusLabel(d.previousStatus)} → '
        '**${ChannelStatusDiff.statusLabel(d.currentStatus)}**$ver$reason',
      );
    }
    buf.writeln();
    if (allApproved) {
      buf.writeln('全部 **$totalChannels** 个已启用渠道均已上架。');
    } else {
      buf.writeln(
        '当前进度：已上架 **$approvedCount** · 审核中 **$auditingCount**'
        '${alertCount > 0 ? " · 异常 **$alertCount**" : ""}',
      );
    }
    return buf.toString().trim();
  }

  /// Compares [previous] and [current] snapshots for [monitoredChannelIds] and
  /// returns a report when any meaningful [AuditStatus] transition occurred.
  static ProjectStatusChangeReport? diff({
    required ProjectConfig project,
    required ChannelRegistry registry,
    required List<String> monitoredChannelIds,
    required Map<String, OnlineStatusSnapshot> previous,
    required Map<String, OnlineStatusSnapshot> current,
    DateTime? checkedAt,
  }) {
    final diffs = <ChannelStatusDiff>[];
    for (final chId in monitoredChannelIds) {
      final prev = previous[chId];
      final next = current[chId];
      if (next == null || next.queryState != QueryState.success) continue;
      if (prev == null || prev.queryState != QueryState.success) {
        if (next.auditStatus == AuditStatus.rejected ||
            next.auditStatus == AuditStatus.offShelf) {
          diffs.add(
            ChannelStatusDiff(
              channelId: chId,
              displayName: registry.byId(chId)?.displayName ?? chId,
              previousStatus: AuditStatus.unknown,
              currentStatus: next.auditStatus,
              versionName: next.versionName,
              versionCode: next.versionCode,
              onShelfVersionName: next.onShelfVersionName,
              onShelfVersionCode: next.onShelfVersionCode,
              message: next.message,
            ),
          );
        }
        continue;
      }

      if (prev.auditStatus != next.auditStatus &&
          next.auditStatus != AuditStatus.unknown) {
        diffs.add(
          ChannelStatusDiff(
            channelId: chId,
            displayName: registry.byId(chId)?.displayName ?? chId,
            previousStatus: prev.auditStatus,
            currentStatus: next.auditStatus,
            versionName: next.versionName,
            versionCode: next.versionCode,
            onShelfVersionName: next.onShelfVersionName,
            onShelfVersionCode: next.onShelfVersionCode,
            message: next.message,
          ),
        );
      }
    }

    if (diffs.isEmpty) return null;
    return ProjectStatusChangeReport(
      project: project,
      diffs: List<ChannelStatusDiff>.unmodifiable(diffs),
      currentStatuses: Map<String, OnlineStatusSnapshot>.unmodifiable(current),
      monitoredChannelIds: List<String>.unmodifiable(monitoredChannelIds),
      checkedAt: checkedAt ?? DateTime.now(),
    );
  }
}

/// Extension point for delivering status change reports (OS notifications,
/// DingTalk robots, interactive cards, webhooks, etc.).
abstract interface class StatusChangeNotifier {
  Future<void> notify(ProjectStatusChangeReport report);
}

/// Background monitor that adaptively polls each market channel independently:
/// - Channels currently in [AuditStatus.auditing] are polled every
///   [auditingInterval] (default 1 hour).
/// - Non-auditing channels (approved/rejected/etc.) are polled once every
///   [idleInterval] (default 24 hours).
class GlobalStatusMonitor {
  GlobalStatusMonitor({
    required this.repository,
    required this.registry,
    this.notifiers = const <StatusChangeNotifier>[],
    this.onProjectStatusesUpdated,
    this.idleInterval = const Duration(hours: 24),
  });

  final ProjectRepository repository;
  final ChannelRegistry registry;
  final List<StatusChangeNotifier> notifiers;
  final void Function(
    String projectId,
    Map<String, OnlineStatusSnapshot> statuses,
  )? onProjectStatusesUpdated;
  final Duration idleInterval;

  Timer? _heartbeat;
  Duration _auditingInterval = const Duration(hours: 1);
  bool _notifyOnAllChanges = false;
  bool _running = false;
  bool _polling = false;
  final Map<String, DateTime> _lastCheckedChannel = <String, DateTime>{};

  bool get isRunning => _running;

  /// Starts or updates the background monitor. Pass `pollMinutes <= 0` to stop.
  void configure({
    required int pollMinutes,
    bool notifyOnAllChanges = false,
  }) {
    _notifyOnAllChanges = notifyOnAllChanges;
    if (pollMinutes <= 0) {
      stop();
      return;
    }
    _auditingInterval = Duration(minutes: pollMinutes);
    if (_running) return;
    _running = true;
    _heartbeat = Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(pollDueProjects()),
    );
    Timer(const Duration(seconds: 8), () {
      if (_running) {
        unawaited(pollDueProjects());
      }
    });
  }

  void stop() {
    _running = false;
    _heartbeat?.cancel();
    _heartbeat = null;
  }

  void dispose() {
    stop();
  }

  /// Evaluates all projects and polls only the individual channels whose
  /// per-channel interval has elapsed.
  Future<void> pollDueProjects({bool force = false}) async {
    if (_polling) return;
    _polling = true;
    try {
      final now = DateTime.now();
      final projects = repository.listProjects();
      final service = StatusService(
        repository: repository,
        registry: registry,
      );

      for (final project in projects) {
        if (!_running && !force) break;
        final projectDir = repository.paths.projectDir(project.id);
        final monitored = project.enabledChannelIds.where((chId) {
          final plugin = registry.byId(chId);
          if (plugin == null || !plugin.requiresMarketUpload) return false;
          return plugin
              .validateCredentials(project.channelFor(chId), projectDir)
              .isEmpty;
        }).toList(growable: false);
        if (monitored.isEmpty) continue;

        final cached = repository.loadRuntimeCache(project.id).onlineStatuses;
        final dueChannels = <String>[];
        for (final chId in monitored) {
          final snap = cached[chId];
          final isAuditing = snap != null &&
              snap.queryState == QueryState.success &&
              snap.auditStatus == AuditStatus.auditing;
          final requiredInterval = isAuditing ? _auditingInterval : idleInterval;
          final lastCheck = _lastCheckTimeForChannel(project.id, chId, snap);
          if (force ||
              lastCheck == null ||
              now.difference(lastCheck) >= requiredInterval) {
            dueChannels.add(chId);
          }
        }
        if (dueChannels.isEmpty) continue;

        for (final chId in dueChannels) {
          _lastCheckedChannel['${project.id}:$chId'] = now;
        }
        final releases = repository.listReleases(project.id);
        final refVer =
            releases.isNotEmpty ? releases.first.versionCode : null;

        final updated = await service.queryChannels(
          project: project,
          channelIds: dueChannels,
          forceRefresh: true,
          referenceVersionCode: refVer,
        );

        final merged = Map<String, OnlineStatusSnapshot>.from(cached)
          ..addAll(updated);
        onProjectStatusesUpdated?.call(project.id, merged);

        final report = ProjectStatusChangeReport.diff(
          project: project,
          registry: registry,
          monitoredChannelIds: monitored,
          previous: cached,
          current: merged,
          checkedAt: DateTime.now(),
        );
        if (report != null && (_notifyOnAllChanges || report.isImportant)) {
          for (final notifier in notifiers) {
            try {
              await notifier.notify(report);
            } catch (_) {
              // Isolate notifier failures from the polling loop.
            }
          }
        }
      }
    } finally {
      _polling = false;
    }
  }

  DateTime? _lastCheckTimeForChannel(
    String projectId,
    String channelId,
    OnlineStatusSnapshot? snap,
  ) {
    final mem = _lastCheckedChannel['$projectId:$channelId'];
    if (mem != null) return mem;
    final ms = snap?.queriedAtMs ?? 0;
    return ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
  }
}
