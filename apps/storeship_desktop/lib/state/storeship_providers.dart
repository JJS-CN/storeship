import 'dart:async';
import 'dart:io';

import 'package:nx_base/nx_base.dart';
import 'package:path/path.dart' as p;
import 'package:storeship_core/storeship_core.dart';

import '../services/desktop_notifier.dart';

// -----------------------------------------------------------------------------
// Core service providers
// -----------------------------------------------------------------------------

final repositoryProvider = Provider<ProjectRepository>((Ref ref) {
  return ProjectRepository();
});

final channelRegistryProvider = Provider<ChannelRegistry>((Ref ref) {
  return ChannelRegistry();
});

final settingsProvider =
    NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.watch(repositoryProvider).loadSettings();

  Future<void> update(AppSettings next) async {
    await ref.read(repositoryProvider).saveSettings(next);
    state = next;
  }
}

final toolLocatorProvider = Provider<ToolLocator>((Ref ref) {
  final settings = ref.watch(settingsProvider);
  return ToolLocator(settings: settings);
});

final doctorReportProvider = FutureProvider<DoctorReport>((Ref ref) {
  final locator = ref.watch(toolLocatorProvider);
  return DoctorService(locator).run();
});

final apkCacheBytesProvider = FutureProvider<int>((Ref ref) {
  return ref.watch(repositoryProvider).calculateApkCacheBytes();
});

// -----------------------------------------------------------------------------
// Projects state
// -----------------------------------------------------------------------------

final projectsProvider =
    NotifierProvider<ProjectsNotifier, List<ProjectConfig>>(
  ProjectsNotifier.new,
);

class ProjectsNotifier extends Notifier<List<ProjectConfig>> {
  bool _backfilled = false;

  @override
  List<ProjectConfig> build() {
    final repo = ref.watch(repositoryProvider);
    final projects = repo.listProjects();
    if (!_backfilled && projects.any((p) => !repo.hasValidAvatar(p))) {
      _backfilled = true;
      unawaited(() async {
        final changed = await repo.backfillMissingAvatars();
        if (changed) {
          reload();
        }
      }());
    }
    return projects;
  }

  void reload() {
    state = ref.read(repositoryProvider).listProjects();
  }

  Future<ProjectConfig> createProject({
    required String name,
    required String packageName,
  }) async {
    final project = ProjectConfig.create(
      name: name,
      packageName: packageName,
    );
    await ref.read(repositoryProvider).saveProject(project);
    reload();
    ref.read(selectedProjectIdProvider.notifier).select(project.id);
    return project;
  }

  Future<void> saveProject(ProjectConfig project) async {
    await ref.read(repositoryProvider).saveProject(project);
    reload();
  }

  Future<void> deleteProject(String projectId) async {
    await ref.read(repositoryProvider).deleteProject(projectId);
    reload();
    final remaining = state;
    final currentId = ref.read(selectedProjectIdProvider);
    if (currentId == projectId) {
      ref
          .read(selectedProjectIdProvider.notifier)
          .select(remaining.isNotEmpty ? remaining.first.id : null);
    }
  }
}

final selectedProjectIdProvider =
    NotifierProvider<SelectedProjectIdNotifier, String?>(
  SelectedProjectIdNotifier.new,
);

class SelectedProjectIdNotifier extends Notifier<String?> {
  @override
  String? build() {
    final projects = ref.read(projectsProvider);
    return projects.isNotEmpty ? projects.first.id : null;
  }

  void select(String? projectId) => state = projectId;
}

final currentProjectProvider = Provider<ProjectConfig?>((Ref ref) {
  final projects = ref.watch(projectsProvider);
  final selectedId = ref.watch(selectedProjectIdProvider);
  if (projects.isEmpty) return null;
  if (selectedId == null) return projects.first;
  for (final proj in projects) {
    if (proj.id == selectedId) return proj;
  }
  return projects.first;
});

// -----------------------------------------------------------------------------
// Online status cache & live queries
// -----------------------------------------------------------------------------

final onlineStatusProvider = NotifierProvider<OnlineStatusNotifier,
    Map<String, OnlineStatusSnapshot>>(OnlineStatusNotifier.new);

class OnlineStatusNotifier
    extends Notifier<Map<String, OnlineStatusSnapshot>> {
  @override
  Map<String, OnlineStatusSnapshot> build() {
    final project = ref.watch(currentProjectProvider);
    if (project == null) return const <String, OnlineStatusSnapshot>{};
    return ref.read(repositoryProvider).loadRuntimeCache(project.id).onlineStatuses;
  }

  Future<void> refreshAll({
    bool forceRefresh = true,
    List<String>? channelIds,
    int? referenceVersionCode,
  }) async {
    final project = ref.read(currentProjectProvider);
    if (project == null) return;
    final refVer =
        referenceVersionCode ?? ref.read(activeReleaseProvider)?.versionCode;
    final service = StatusService(
      repository: ref.read(repositoryProvider),
      registry: ref.read(channelRegistryProvider),
    );
    await service.queryChannels(
      project: project,
      channelIds: channelIds,
      forceRefresh: forceRefresh,
      referenceVersionCode: refVer,
      onChannelUpdated: (OnlineStatusSnapshot snap) {
        final next = Map<String, OnlineStatusSnapshot>.from(state);
        next[snap.channelId] = snap;
        state = next;
      },
    );
  }

  /// Applies fresh snapshots discovered by the background [GlobalStatusMonitor]
  /// when they belong to the currently selected project.
  void applyExternalUpdate(
    String projectId,
    Map<String, OnlineStatusSnapshot> statuses,
  ) {
    final current = ref.read(currentProjectProvider);
    if (current == null || current.id != projectId) return;
    state = Map<String, OnlineStatusSnapshot>.from(statuses);
  }
}

/// Extension point for status-change notifiers (OS notifications + DingTalk
/// custom robot + DingTalk interactive card).
final statusNotifiersProvider = Provider<List<StatusChangeNotifier>>((Ref ref) {
  return <StatusChangeNotifier>[
    const OsDesktopStatusNotifier(),
    DingTalkWebhookNotifier(
      settingsProvider: () => ref.read(settingsProvider),
    ),
    DingTalkCardNotifier(
      settingsProvider: () => ref.read(settingsProvider),
      repository: ref.read(repositoryProvider),
      registry: ref.read(channelRegistryProvider),
    ),
  ];
});

/// Global adaptive background status monitor across all projects.
final globalStatusMonitorProvider = Provider<GlobalStatusMonitor>((Ref ref) {
  final monitor = GlobalStatusMonitor(
    repository: ref.read(repositoryProvider),
    registry: ref.read(channelRegistryProvider),
    notifiers: ref.read(statusNotifiersProvider),
    onProjectStatusesUpdated: (
      String projectId,
      Map<String, OnlineStatusSnapshot> statuses,
    ) {
      ref
          .read(onlineStatusProvider.notifier)
          .applyExternalUpdate(projectId, statuses);
    },
  );

  final initial = ref.read(settingsProvider);
  monitor.configure(
    pollMinutes: initial.statusPollMinutes,
    notifyOnAllChanges: initial.notifyOnAllChanges,
  );

  ref.listen<AppSettings>(settingsProvider, (AppSettings? prev, AppSettings next) {
    if (prev?.statusPollMinutes != next.statusPollMinutes ||
        prev?.notifyOnAllChanges != next.notifyOnAllChanges) {
      monitor.configure(
        pollMinutes: next.statusPollMinutes,
        notifyOnAllChanges: next.notifyOnAllChanges,
      );
    }
  });

  ref.onDispose(monitor.dispose);
  return monitor;
});

// -----------------------------------------------------------------------------
// Releases history & active release draft
// -----------------------------------------------------------------------------

final releasesProvider =
    NotifierProvider<ReleasesNotifier, List<ReleaseRecord>>(
  ReleasesNotifier.new,
);

class ReleasesNotifier extends Notifier<List<ReleaseRecord>> {
  @override
  List<ReleaseRecord> build() {
    final project = ref.watch(currentProjectProvider);
    if (project == null) return const <ReleaseRecord>[];
    return ref.read(repositoryProvider).listReleases(project.id);
  }

  void reload() {
    final project = ref.read(currentProjectProvider);
    if (project == null) {
      state = const <ReleaseRecord>[];
      return;
    }
    state = ref.read(repositoryProvider).listReleases(project.id);
  }

  /// Inspects an APK and creates/updates the corresponding [ReleaseRecord].
  Future<ReleaseRecord> selectApk(String apkPath) async {
    final project = ref.read(currentProjectProvider);
    if (project == null) {
      throw StateError('请先创建或选择一个项目');
    }
    if (!isValidAndroidPackageName(project.packageName)) {
      throw StateError('请先在「项目配置」中配置合法的 Android 包名');
    }
    final repo = ref.read(repositoryProvider);
    final toolchain = ApkToolchain(ref.read(toolLocatorProvider));
    final tempIcon = p.join(
      Directory.systemTemp.path,
      'storeship_icon_${DateTime.now().millisecondsSinceEpoch}.png',
    );
    final apkMeta = await toolchain.inspectApk(
      apkPath,
      iconOutputPath: tempIcon,
    );

    if (apkMeta.packageName != project.packageName) {
      if (apkMeta.iconFile.isNotEmpty && await File(apkMeta.iconFile).exists()) {
        await File(apkMeta.iconFile).delete();
      }
      throw StateError(
        'APK 包名不匹配：项目配置为 ${project.packageName}，实际为 ${apkMeta.packageName}',
      );
    }

    var relIcon = '';
    var dstIconPath = '';
    if (apkMeta.iconFile.isNotEmpty && await File(apkMeta.iconFile).exists()) {
      final dstIcon = p.join(
        repo.paths.releaseDir(project.id, apkMeta.versionCode),
        'icon.png',
      );
      await File(dstIcon).parent.create(recursive: true);
      await File(apkMeta.iconFile).copy(dstIcon);
      await File(apkMeta.iconFile).delete();
      relIcon = 'icon.png';
      dstIconPath = dstIcon;
    }

    if (dstIconPath.isNotEmpty && !repo.hasValidAvatar(project)) {
      await repo.saveProjectAvatar(project, dstIconPath);
      ref.read(projectsProvider.notifier).reload();
    }

    final existing = repo.getRelease(project.id, apkMeta.versionCode);
    final prevReleases = repo
        .listReleases(project.id)
        .where((r) => r.versionCode < apkMeta.versionCode)
        .toList();
    final prevIconMd5 =
        prevReleases.isNotEmpty ? prevReleases.first.apk.iconMd5 : '';
    final iconChanged = apkMeta.iconMd5.isNotEmpty &&
        (prevIconMd5.isEmpty || prevIconMd5 != apkMeta.iconMd5);

    final now = DateTime.now().toUtc();
    final release = (existing ??
            ReleaseRecord(
              versionCode: apkMeta.versionCode,
              versionName: apkMeta.versionName,
              createdAt: now,
              updatedAt: now,
              notes: const ReleaseNotes(),
            ))
        .copyWith(
      versionName: apkMeta.versionName,
      updatedAt: now,
      apk: apkMeta.copyWith(iconFile: relIcon),
      notes: (existing?.notes ?? const ReleaseNotes())
          .copyWith(iconChanged: iconChanged),
    );

    await repo.saveRelease(project.id, release);
    reload();
    ref.read(activeReleaseVersionProvider.notifier).select(release.versionCode);
    if (project.enabledChannelIds.isNotEmpty) {
      unawaited(
        ref.read(onlineStatusProvider.notifier).refreshAll(
              forceRefresh: false,
              referenceVersionCode: release.versionCode,
            ),
      );
    }
    return release;
  }

  Future<void> saveRelease(ReleaseRecord release) async {
    final project = ref.read(currentProjectProvider);
    if (project == null) return;
    await ref.read(repositoryProvider).saveRelease(project.id, release);
    reload();
  }

  Future<void> cleanArtifacts(int versionCode) async {
    final project = ref.read(currentProjectProvider);
    if (project == null) return;
    await ref
        .read(repositoryProvider)
        .cleanReleaseArtifacts(project.id, versionCode);
    reload();
  }
}

final activeReleaseVersionProvider =
    NotifierProvider<ActiveReleaseVersionNotifier, int?>(
  ActiveReleaseVersionNotifier.new,
);

class ActiveReleaseVersionNotifier extends Notifier<int?> {
  @override
  int? build() {
    final releases = ref.watch(releasesProvider);
    return releases.isNotEmpty ? releases.first.versionCode : null;
  }

  void select(int? versionCode) => state = versionCode;
}

final activeReleaseProvider = Provider<ReleaseRecord?>((Ref ref) {
  final releases = ref.watch(releasesProvider);
  final activeVer = ref.watch(activeReleaseVersionProvider);
  if (releases.isEmpty) return null;
  if (activeVer == null) return releases.first;
  for (final r in releases) {
    if (r.versionCode == activeVer) return r;
  }
  return releases.first;
});

// -----------------------------------------------------------------------------
// Live publish pipeline controller
// -----------------------------------------------------------------------------

class ChannelLiveProgress {
  const ChannelLiveProgress({
    required this.channelId,
    required this.phase,
    required this.message,
    this.progress,
  });

  final String channelId;
  final ChannelPhase phase;
  final String message;
  final double? progress;
}

class PublishRunState {
  const PublishRunState({
    this.isRunning = false,
    this.stage,
    this.stageMessage = '',
    this.channelProgress = const <String, ChannelLiveProgress>{},
    this.logs = const <PipelineLogEvent>[],
    this.lastFinished,
  });

  final bool isRunning;
  final PipelineStage? stage;
  final String stageMessage;
  final Map<String, ChannelLiveProgress> channelProgress;
  final List<PipelineLogEvent> logs;
  final PipelineFinishedEvent? lastFinished;

  PublishRunState copyWith({
    bool? isRunning,
    PipelineStage? stage,
    String? stageMessage,
    Map<String, ChannelLiveProgress>? channelProgress,
    List<PipelineLogEvent>? logs,
    PipelineFinishedEvent? lastFinished,
  }) {
    return PublishRunState(
      isRunning: isRunning ?? this.isRunning,
      stage: stage ?? this.stage,
      stageMessage: stageMessage ?? this.stageMessage,
      channelProgress: channelProgress ?? this.channelProgress,
      logs: logs ?? this.logs,
      lastFinished: lastFinished ?? this.lastFinished,
    );
  }
}

final publishControllerProvider =
    NotifierProvider<PublishController, PublishRunState>(PublishController.new);

class PublishController extends Notifier<PublishRunState> {
  CancelToken? _cancelToken;
  StreamSubscription<PipelineEvent>? _sub;

  @override
  PublishRunState build() {
    ref.onDispose(() {
      _sub?.cancel();
      _cancelToken?.cancel('disposed');
    });
    return const PublishRunState();
  }

  Future<void> start({
    required PublishMode mode,
    required List<String> targetChannels,
    String? outputDirOverride,
    bool dryRun = false,
  }) async {
    if (state.isRunning) return;
    final project = ref.read(currentProjectProvider);
    final release = ref.read(activeReleaseProvider);
    if (project == null || release == null) {
      NxToast.error('请先选择项目并导入基础 APK');
      return;
    }

    final repo = ref.read(repositoryProvider);
    var activeProject = project;
    if (mode != PublishMode.packageOnly && release.apk.iconFile.isNotEmpty) {
      final releaseIconPath = repo.paths.resolveReleasePath(
        project.id,
        release.versionCode,
        release.apk.iconFile,
      );
      if (await File(releaseIconPath).exists()) {
        try {
          activeProject =
              await repo.saveProjectAvatar(project, releaseIconPath);
          final avatarAbs = repo.paths.resolveProjectPath(
            activeProject.id,
            activeProject.avatarFile,
          );
          await FileImage(File(avatarAbs)).evict();
          ref.read(projectsProvider.notifier).reload();
        } catch (_) {
          // Non-fatal: logo sync must not block publishing.
        }
      }
    }
    final settings = ref.read(settingsProvider);
    final toolchain = ApkToolchain(ref.read(toolLocatorProvider));
    final pipeline = PublishPipeline(
      repository: repo,
      registry: ref.read(channelRegistryProvider),
      toolchain: toolchain,
    );

    _cancelToken = CancelToken();
    state = const PublishRunState(
      isRunning: true,
      stage: PipelineStage.validating,
      stageMessage: '正在启动流水线...',
    );

    final ctx = PublishContext(
      project: activeProject,
      projectDir: repo.paths.projectDir(activeProject.id),
      release: release,
      releaseDir: repo.paths.releaseDir(project.id, release.versionCode),
      mode: mode,
      targetChannels: targetChannels,
      concurrency: 1,
      outputDir: outputDirOverride ?? project.defaultOutputDir,
      outputNamingTemplate: settings.outputNamingTemplate,
      dryRun: dryRun,
    );

    final onlineStatuses = ref.read(onlineStatusProvider);

    final logFile = File(p.join(ctx.releaseDir, 'publish.log'));
    try {
      await logFile.parent.create(recursive: true);
      await logFile.writeAsString(
        '=== Publish Run ${DateTime.now().toIso8601String()} '
        '(mode=${mode.name}, channels=${targetChannels.join(",")}) ===\n',
        mode: FileMode.append,
      );
    } catch (_) {
      // non-fatal
    }

    void appendLogLine(String line) {
      try {
        logFile.writeAsStringSync(
          '[${DateTime.now().toIso8601String()}] $line\n',
          mode: FileMode.append,
          flush: true,
        );
      } catch (_) {
        // non-fatal
      }
    }

    _sub = pipeline
        .run(ctx, onlineStatuses: onlineStatuses, cancelToken: _cancelToken)
        .listen(
      (PipelineEvent event) {
        switch (event) {
          case StageChangedEvent(:final stage, :final message):
            appendLogLine('STAGE [${stage.name}] $message');
            state = state.copyWith(stage: stage, stageMessage: message);
          case ChannelProgressEvent():
            final pct = event.progress != null
                ? ' (${(event.progress! * 100).toStringAsFixed(0)}%)'
                : '';
            appendLogLine(
              'CHANNEL [${event.channelId}] ${event.phase.name}$pct ${event.message}',
            );
            final next = Map<String, ChannelLiveProgress>.from(
              state.channelProgress,
            );
            next[event.channelId] = ChannelLiveProgress(
              channelId: event.channelId,
              phase: event.phase,
              message: event.message,
              progress: event.progress,
            );
            state = state.copyWith(channelProgress: next);
          case PipelineLogEvent():
            final ch = event.channelId != null ? '[${event.channelId}] ' : '';
            appendLogLine('${event.level.name.toUpperCase()} $ch${event.message}');
            final nextLogs = <PipelineLogEvent>[...state.logs, event];
            state = state.copyWith(logs: nextLogs);
          case PipelineFinishedEvent():
            appendLogLine(
              'FINISHED cancelled=${event.cancelled} '
              'ok=${event.succeededChannels.join(",")} '
              'failed=${event.failedChannels.join(",")} '
              'skipped=${event.skippedChannels.join(",")}',
            );
            final isMarketPublish = mode != PublishMode.packageOnly;
            final remainingProgress = isMarketPublish
                ? Map<String, ChannelLiveProgress>.fromEntries(
                    state.channelProgress.entries.where(
                      (e) => e.value.phase == ChannelPhase.failed,
                    ),
                  )
                : state.channelProgress;
            state = state.copyWith(
              isRunning: false,
              channelProgress: remainingProgress,
              lastFinished: event,
            );
            ref.read(releasesProvider.notifier).reload();
            if (isMarketPublish && !event.cancelled) {
              unawaited(
                ref.read(onlineStatusProvider.notifier).refreshAll(
                      forceRefresh: true,
                      referenceVersionCode: release.versionCode,
                    ),
              );
            }
            if (event.cancelled) {
              NxToast.warning('发布任务已取消');
            } else if (event.isAllSuccess) {
              NxToast.success(
                '流程完成：成功 ${event.succeededChannels.length} 个渠道',
              );
            } else {
              NxToast.error(
                '部分渠道失败：成功 ${event.succeededChannels.length} / 失败 ${event.failedChannels.length}',
              );
            }
        }
      },
      onError: (Object err, StackTrace st) {
        appendLogLine('ERROR $err\n$st');
        state = state.copyWith(isRunning: false);
        NxToast.error('流水线执行异常: $err');
      },
    );
  }

  void cancel() {
    _cancelToken?.cancel('用户手动取消');
  }

  void clearChannelProgress() {
    if (state.isRunning) return;
    state = state.copyWith(
      channelProgress: const <String, ChannelLiveProgress>{},
    );
  }

  void clearLogs() {
    state = state.copyWith(logs: const <PipelineLogEvent>[]);
  }
}
