import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:file_picker/file_picker.dart';
import 'package:nx_base/nx_base.dart';
import 'package:path/path.dart' as p;
import 'package:storeship_core/storeship_core.dart';

import '../state/storeship_providers.dart';
import '../theme/storeship_theme.dart';
import '../widgets/project_manager_dialog.dart';
import '../widgets/storeship_ui.dart';

class PublishWorkbenchPage extends ConsumerStatefulWidget {
  const PublishWorkbenchPage({super.key});

  @override
  ConsumerState<PublishWorkbenchPage> createState() =>
      _PublishWorkbenchPageState();
}

class _PublishWorkbenchPageState extends ConsumerState<PublishWorkbenchPage> {
  final TextEditingController _notesCtrl = TextEditingController();
  Timer? _notesDebounce;
  int? _loadedReleaseVer;
  String? _loadedProjectId;
  final Set<String> _excludedChannels = <String>{};
  final Set<String> _packageSelectedChannels = <String>{'official'};
  PublishMode _mode = PublishMode.publish;
  late String _packageOutputDir = _defaultDownloadsDir();

  static String _defaultDownloadsDir() {
    final home = Platform.isWindows
        ? Platform.environment['USERPROFILE']
        : Platform.environment['HOME'];
    if (home == null || home.trim().isEmpty) return '';
    return p.join(home, 'Downloads');
  }

  @override
  void dispose() {
    _notesDebounce?.cancel();
    _notesCtrl.dispose();
    super.dispose();
  }

  void _syncSelection(ProjectConfig project, ReleaseRecord? release) {
    if (_loadedProjectId != project.id) {
      _loadedProjectId = project.id;
      _loadedReleaseVer = null;
      _excludedChannels.clear();
      _packageSelectedChannels
        ..clear()
        ..add('official');
    }
    if (release != null && _loadedReleaseVer != release.versionCode) {
      _loadedReleaseVer = release.versionCode;
      _notesCtrl.text = release.notes.updateDesc;
    } else if (release == null && _loadedReleaseVer != null) {
      _loadedReleaseVer = null;
      _notesCtrl.clear();
    }
  }

  void _scheduleSaveNotes(ReleaseRecord release) {
    _notesDebounce?.cancel();
    _notesDebounce = Timer(const Duration(milliseconds: 400), () {
      _saveNotes(release);
    });
  }

  Future<void> _saveNotes(ReleaseRecord release) async {
    _notesDebounce?.cancel();
    await ref.read(releasesProvider.notifier).saveRelease(
          release.copyWith(
            notes: release.notes.copyWith(updateDesc: _notesCtrl.text),
          ),
        );
  }

  Future<void> _updateScreenshots(
    ReleaseRecord release,
    List<String> nextShots,
  ) async {
    await ref.read(releasesProvider.notifier).saveRelease(
          release.copyWith(
            notes: release.notes.copyWith(screenshots: nextShots),
          ),
        );
  }

  Future<void> _pickApk() async {
    final downloads = _defaultDownloadsDir();
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: <String>['apk'],
      initialDirectory:
          downloads.isNotEmpty && Directory(downloads).existsSync()
              ? downloads
              : null,
    );
    final path = picked?.files.firstOrNull?.path;
    if (path == null) return;
    try {
      final next = await ref.read(releasesProvider.notifier).selectApk(path);
      _loadedReleaseVer = next.versionCode;
      _notesCtrl.text = next.notes.updateDesc;
      NxToast.success('已加载 v${next.versionName} (${next.versionCode})');
    } catch (e) {
      NxToast.error(e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final project = ref.watch(currentProjectProvider);
    final release = ref.watch(activeReleaseProvider);
    final allReleases = ref.watch(releasesProvider);
    final registry = ref.watch(channelRegistryProvider);
    final onlineStatuses = ref.watch(onlineStatusProvider);
    final runState = ref.watch(publishControllerProvider);
    final repo = ref.watch(repositoryProvider);
    final settings = ref.watch(settingsProvider);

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

    _syncSelection(project, release);

    final enabledChannels = <String>[
      if (_mode == PublishMode.packageOnly &&
          !project.enabledChannelIds.contains('official') &&
          registry.byId('official') != null)
        'official',
      ...project.enabledChannelIds,
    ];
    bool isChannelAuditing(String chId) {
      if (_mode != PublishMode.publish) return false;
      if (registry.byId(chId)?.requiresMarketUpload != true) return false;
      final st = onlineStatuses[chId];
      return st != null &&
          st.queryState == QueryState.success &&
          st.auditStatus == AuditStatus.auditing;
    }

    final selectableChannels = _mode == PublishMode.packageOnly
        ? enabledChannels
        : enabledChannels
            .where((id) => !isChannelAuditing(id))
            .toList(growable: false);

    final activeTargetChannels = _mode == PublishMode.packageOnly
        ? enabledChannels
            .where((id) => _packageSelectedChannels.contains(id))
            .toList(growable: false)
        : selectableChannels
            .where((id) => !_excludedChannels.contains(id))
            .toList(growable: false);

    final enabledMarketChannels = _mode == PublishMode.publish
        ? enabledChannels
            .where((id) => registry.byId(id)?.requiresMarketUpload == true)
            .toList(growable: false)
        : const <String>[];
    final allEnabledAuditing = enabledMarketChannels.isNotEmpty &&
        enabledMarketChannels.every(isChannelAuditing);
    final contentLocked = runState.isRunning || allEnabledAuditing;

    // Live preflight check for the right-hand execution console
    final PreflightReport? rawPreflight = release == null
        ? null
        : PreflightChecker(paths: repo.paths, registry: registry).checkRun(
            context: PublishContext(
              project: project,
              projectDir: repo.paths.projectDir(project.id),
              release: release.copyWith(
                notes: release.notes.copyWith(updateDesc: _notesCtrl.text),
              ),
              releaseDir:
                  repo.paths.releaseDir(project.id, release.versionCode),
              mode: _mode,
              targetChannels: activeTargetChannels,
              concurrency: settings.defaultConcurrency,
              outputDir: project.defaultOutputDir,
              outputNamingTemplate: settings.outputNamingTemplate,
            ),
            onlineStatuses: onlineStatuses,
          );
    final PreflightReport? runPreflight = rawPreflight == null
        ? null
        : (allEnabledAuditing
            ? PreflightReport(<PreflightIssue>[
                for (final issue in rawPreflight.issues)
                  issue.scope == 'channels'
                      ? const PreflightIssue(
                          severity: CheckSeverity.error,
                          scope: 'channels',
                          message: '所有渠道均在审核中，暂无可发布渠道',
                        )
                      : issue,
              ])
            : rawPreflight);

    return SafeArea(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final wide = constraints.maxWidth >= 920;

          final leftFlow = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Step 1: Base APK
              const StoreShipSectionHeader(title: '1. 基础 APK'),
              _buildApkSurface(
                c: c,
                project: project,
                release: release,
                repo: repo,
                isRunning: runState.isRunning,
              ),
              const SizedBox(height: 20),

              // Step 2 (both modes): Target channels (with live status & inline progress)
              StoreShipSectionHeader(
                title:
                    '2. 目标渠道 (${activeTargetChannels.length}/${enabledChannels.length})',
                trailing: runState.isRunning
                    ? const StatusPill(
                        label: '已锁定',
                        icon: LucideIcons.lock,
                        tone: BadgeTone.neutral,
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (_mode == PublishMode.publish &&
                              enabledChannels.isNotEmpty) ...<Widget>[
                            GhostButton(
                              density: ButtonDensity.compact,
                              onPressed: () {
                                ref
                                    .read(publishControllerProvider.notifier)
                                    .clearChannelProgress();
                                ref
                                    .read(onlineStatusProvider.notifier)
                                    .refreshAll(
                                      forceRefresh: true,
                                      referenceVersionCode:
                                          release?.versionCode,
                                    );
                              },
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(LucideIcons.refreshCw, size: 12),
                                  SizedBox(width: 4),
                                  Text('刷新状态', style: TextStyle(fontSize: 12)),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          if (selectableChannels.isNotEmpty)
                            GhostButton(
                              density: ButtonDensity.compact,
                              onPressed: () {
                                setState(() {
                                  if (_mode == PublishMode.packageOnly) {
                                    if (activeTargetChannels.length ==
                                        selectableChannels.length) {
                                      _packageSelectedChannels.clear();
                                    } else {
                                      _packageSelectedChannels
                                        ..clear()
                                        ..addAll(selectableChannels);
                                    }
                                  } else {
                                    if (activeTargetChannels.length ==
                                        selectableChannels.length) {
                                      _excludedChannels
                                          .addAll(selectableChannels);
                                    } else {
                                      _excludedChannels
                                          .removeAll(selectableChannels);
                                    }
                                  }
                                });
                              },
                              child: Text(
                                activeTargetChannels.length ==
                                        selectableChannels.length
                                    ? '全部取消'
                                    : '全选',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                        ],
                      ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: StoreShipTokens.easeOut,
                alignment: Alignment.topCenter,
                child: _buildTargetChannelsSurface(
                  c: c,
                  project: project,
                  repo: repo,
                  registry: registry,
                  enabledChannels: enabledChannels,
                  onlineStatuses: onlineStatuses,
                  channelProgress: runState.channelProgress,
                  isRunning: runState.isRunning,
                ),
              ),
              const SizedBox(height: 20),

              // Step 3: Release notes & screenshots (publish mode) OR Export directory (packageOnly)
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: StoreShipTokens.easeOut,
                alignment: Alignment.topCenter,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 160),
                  switchInCurve: StoreShipTokens.easeOut,
                  switchOutCurve: StoreShipTokens.easeOut,
                  layoutBuilder: (Widget? currentChild, List<Widget> prev) {
                    return Stack(
                      alignment: Alignment.topCenter,
                      children: <Widget>[
                        ...prev,
                        if (currentChild != null) currentChild,
                      ],
                    );
                  },
                  child: _mode == PublishMode.publish
                      ? Column(
                          key: const ValueKey<String>('step3_publish'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            StoreShipSectionHeader(
                              title: '3. 发布内容',
                              trailing: contentLocked
                                  ? const StatusPill(
                                      label: '已锁定',
                                      icon: LucideIcons.lock,
                                      tone: BadgeTone.neutral,
                                    )
                                  : (release != null
                                      ? _buildReuseNotesButton(
                                          release: release,
                                          allReleases: allReleases,
                                          isRunning: contentLocked,
                                        )
                                      : null),
                            ),
                            _buildReleaseContentSurface(
                              c: c,
                              project: project,
                              release: release,
                              repo: repo,
                              isRunning: contentLocked,
                            ),
                          ],
                        )
                      : Column(
                          key: const ValueKey<String>('step3_package'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            const StoreShipSectionHeader(title: '3. 导出目录'),
                            _buildExportDirSurface(
                              c: c,
                              isRunning: runState.isRunning,
                            ),
                          ],
                        ),
                ),
              ),
            ],
          );

          final rightConsole = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const StoreShipSectionHeader(title: '执行面板'),
              _buildExecutionSurface(
                c: c,
                release: release,
                activeTargetChannels: activeTargetChannels,
                runPreflight: runPreflight,
                runState: runState,
              ),
              if (runState.logs.isNotEmpty) ...<Widget>[
                const SizedBox(height: 20),
                StoreShipSectionHeader(
                  title: '实时日志 (${runState.logs.length})',
                  trailing: GhostButton(
                    density: ButtonDensity.compact,
                    onPressed: () => ref
                        .read(publishControllerProvider.notifier)
                        .clearLogs(),
                    child: const Text('清空', style: TextStyle(fontSize: 12)),
                  ),
                ),
                _buildLogsSurface(c: c, runState: runState),
              ],
            ],
          );

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(28, 22, 28, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // Page Header (Cairn style)
                Wrap(
                  spacing: 16,
                  runSpacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '发布',
                          style: StoreShipTokens.pageTitle(c.foreground),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${project.name} · ${project.packageName}',
                          style: StoreShipTokens.meta(c.mutedForeground),
                        ),
                      ],
                    ),
                    SegmentedTabBar<PublishMode>(
                      value: _mode,
                      items: const <SegmentedTabItem<PublishMode>>[
                        SegmentedTabItem<PublishMode>(
                          value: PublishMode.publish,
                          label: '发布到市场',
                          icon: LucideIcons.rocket,
                        ),
                        SegmentedTabItem<PublishMode>(
                          value: PublishMode.packageOnly,
                          label: '仅打渠道包',
                          icon: LucideIcons.package,
                        ),
                      ],
                      onChanged: (PublishMode next) {
                        if (!runState.isRunning) {
                          setState(() => _mode = next);
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                // Two-column desktop layout / stacked narrow layout
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: leftFlow),
                      const SizedBox(width: 24),
                      SizedBox(width: 344, child: rightConsole),
                    ],
                  )
                else ...<Widget>[
                  leftFlow,
                  const SizedBox(height: 24),
                  rightConsole,
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget? _buildReuseNotesButton({
    required ReleaseRecord release,
    required List<ReleaseRecord> allReleases,
    required bool isRunning,
  }) {
    if (_notesCtrl.text.trim().isNotEmpty) return null;
    final prevRelease = allReleases
        .where(
          (r) =>
              r.versionCode < release.versionCode &&
              r.channelResults.isNotEmpty &&
              r.notes.updateDesc.trim().isNotEmpty,
        )
        .firstOrNull;
    if (prevRelease == null) return null;
    return GhostButton(
      density: ButtonDensity.compact,
      onPressed: isRunning
          ? null
          : () async {
              _notesCtrl.text = prevRelease.notes.updateDesc;
              setState(() {});
              await _saveNotes(release);
              NxToast.info('已复用 v${prevRelease.versionName} 的更新说明');
            },
      child: Text(
        '复用 v${prevRelease.versionName} 文案',
        style: const TextStyle(fontSize: 12),
      ),
    );
  }

  Widget _buildApkSurface({
    required ColorScheme c,
    required ProjectConfig project,
    required ReleaseRecord? release,
    required ProjectRepository repo,
    required bool isRunning,
  }) {
    if (release == null || release.apk.sourcePath.isEmpty) {
      return StoreShipInteractiveSurface(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        onTap: isRunning ? null : _pickApk,
        child: Row(
          children: <Widget>[
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: c.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(11),
              ),
              alignment: Alignment.center,
              child: Icon(
                LucideIcons.fileUp,
                size: 20,
                color: c.primary,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '选择基础 APK 包',
                    style: StoreShipTokens.cardTitle(c.foreground),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '自动解析图标、版本号与 ABI；所有对齐、签名与拆包均在隔离副本执行，不改动原文件。',
                    style: StoreShipTokens.meta(c.mutedForeground),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final sizeMb = (release.apk.fileSize / (1024 * 1024)).toStringAsFixed(2);
    return StoreShipInteractiveSurface(
      padding: const EdgeInsets.all(16),
      onTap: isRunning ? null : _pickApk,
      child: Row(
        children: <Widget>[
          if (release.apk.iconFile.isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: Image.file(
                File(
                  repo.paths.resolveReleasePath(
                    project.id,
                    release.versionCode,
                    release.apk.iconFile,
                  ),
                ),
                width: 48,
                height: 48,
                errorBuilder: (_, __, ___) => _fallbackApkIcon(c),
              ),
            )
          else
            _fallbackApkIcon(c),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        release.apk.label.isEmpty
                            ? project.name
                            : release.apk.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: StoreShipTokens.cardTitle(c.foreground),
                      ),
                    ),
                    const SizedBox(width: 8),
                    StatusPill(
                      label: 'v${release.versionName} (${release.versionCode})',
                      tone: BadgeTone.primary,
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: <Widget>[
                    Text(
                      '$sizeMb MB',
                      style: StoreShipTokens.meta(c.mutedForeground),
                    ),
                    Text(
                      'ABI: ${release.apk.abis.isEmpty ? "通用" : release.apk.abis.join(", ")}',
                      style: StoreShipTokens.meta(c.mutedForeground),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  release.apk.sourcePath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: c.mutedForeground),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _fallbackApkIcon(ColorScheme c) {
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: c.muted,
        borderRadius: BorderRadius.circular(11),
      ),
      alignment: Alignment.center,
      child: Icon(LucideIcons.package, size: 22, color: c.mutedForeground),
    );
  }

  Widget _buildExportDirSurface({
    required ColorScheme c,
    required bool isRunning,
  }) {
    return StoreShipSurface(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: <Widget>[
          Icon(LucideIcons.folderOutput, size: 18, color: c.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _packageOutputDir.isEmpty ? '默认版本 exports/ 目录' : _packageOutputDir,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: c.foreground,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '生成的渠道 APK 将导出到此目录',
                  style: StoreShipTokens.meta(c.mutedForeground),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          OutlineButton(
            size: ButtonSize.small,
            onPressed: isRunning
                ? null
                : () async {
                    final dir = await FilePicker.platform.getDirectoryPath(
                      initialDirectory:
                          _packageOutputDir.isNotEmpty &&
                                  Directory(_packageOutputDir).existsSync()
                              ? _packageOutputDir
                              : null,
                    );
                    if (dir != null) {
                      setState(() => _packageOutputDir = dir);
                    }
                  },
            child: const Text('选择目录'),
          ),
          if (_packageOutputDir.isNotEmpty) ...<Widget>[
            const SizedBox(width: 6),
            GhostButton(
              density: ButtonDensity.icon,
              onPressed: () => revealInFileManager(_packageOutputDir),
              child: Icon(
                LucideIcons.folderOpen,
                size: 14.5,
                color: c.mutedForeground,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReleaseContentSurface({
    required ColorScheme c,
    required ProjectConfig project,
    required ReleaseRecord? release,
    required ProjectRepository repo,
    required bool isRunning,
  }) {
    if (release == null) {
      return StoreShipSurface(
        padding: const EdgeInsets.all(18),
        child: Text(
          '导入基础 APK 后，可在此编辑本次版本的更新说明与市场宣传图。',
          style: StoreShipTokens.body(c.mutedForeground),
        ),
      );
    }

    final shots = release.notes.screenshots;
    final shotCount = shots.length;

    final shotValid = shotCount == 0 || (shotCount >= 3 && shotCount <= 5);
    final shotHint = shotCount == 0
        ? '未上传（沿用线上截图）'
        : shotValid
            ? '$shotCount / 5 张 · 发布时自动压缩至 <1MB'
            : '当前 $shotCount 张 · 市场要求 3~5 张';

    return StoreShipSurface(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '更新说明',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: c.foreground,
                ),
              ),
              const Spacer(),
              Text(
                '${_notesCtrl.text.length} 字',
                style: StoreShipTokens.meta(c.mutedForeground),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _notesCtrl,
            enabled: !isRunning,
            maxLines: 4,
            placeholder: const Text('输入本次版本更新日志（提交市场时必填）'),
            onChanged: (_) {
              setState(() {});
              _scheduleSaveNotes(release);
            },
          ),
          const SizedBox(height: 16),
          Divider(height: 1, thickness: 0.75, color: context.ssDivider),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Text(
                '市场图',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: c.foreground,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  shotHint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: shotValid ? c.mutedForeground : c.destructive,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _DraggableScreenshotStrip(
            shots: shots,
            resolvePath: (String rel) => repo.paths.resolveReleasePath(
              project.id,
              release.versionCode,
              rel,
            ),
            disabled: isRunning,
            onReorder: (List<String> next) => _updateScreenshots(release, next),
            onPreview: (int index) => _openScreenshotPreview(
              context: context,
              shots: shots,
              initialIndex: index,
              resolvePath: (String rel) => repo.paths.resolveReleasePath(
                project.id,
                release.versionCode,
                rel,
              ),
            ),
            onDelete: (int index) {
              final next = List<String>.from(shots)..removeAt(index);
              _updateScreenshots(release, next);
            },
            onAdd: () async {
              final picked = await FilePicker.platform.pickFiles(
                type: FileType.image,
                allowMultiple: true,
              );
              if (picked == null) return;
              final paths = picked.files
                  .map((f) => f.path)
                  .whereType<String>()
                  .toList();
              if (paths.isEmpty) return;
              final imported = await repo.importScreenshots(
                project.id,
                release.versionCode,
                paths,
              );
              final merged = <String>[...shots, ...imported];
              if (merged.length > 5) {
                NxToast.warning('最多保留 5 张市场图，已自动截取前 5 张');
              }
              await _updateScreenshots(
                release,
                merged.take(5).toList(growable: false),
              );
            },
          ),
        ],
      ),
    );
  }

  void _openScreenshotPreview({
    required BuildContext context,
    required List<String> shots,
    required int initialIndex,
    required String Function(String relPath) resolvePath,
  }) {
    if (shots.isEmpty) return;
    showNxDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        var current = initialIndex.clamp(0, shots.length - 1);
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setDialogState) {
            final c = ctx.ssColors;
            final abs = resolvePath(shots[current]);
            final maxHeight = MediaQuery.sizeOf(ctx).height * 0.68;
            return NxDialog(
              maxWidth: 520,
              title: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '市场图预览 (${current + 1}/${shots.length})',
                      style: StoreShipTokens.cardTitle(c.foreground).copyWith(
                        fontFeatures: StoreShipTokens.tabularNums,
                      ),
                    ),
                  ),
                  if (shots.length > 1) ...<Widget>[
                    GhostButton(
                      density: ButtonDensity.icon,
                      size: ButtonSize.small,
                      onPressed: current > 0
                          ? () => setDialogState(() => current -= 1)
                          : null,
                      child: const Icon(LucideIcons.chevronLeft, size: 15),
                    ),
                    GhostButton(
                      density: ButtonDensity.icon,
                      size: ButtonSize.small,
                      onPressed: current < shots.length - 1
                          ? () => setDialogState(() => current += 1)
                          : null,
                      child: const Icon(LucideIcons.chevronRight, size: 15),
                    ),
                  ],
                ],
              ),
              actions: <Widget>[
                OutlineButton(
                  size: ButtonSize.small,
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('关闭'),
                ),
              ],
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: Center(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.file(
                      File(abs),
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTargetChannelsSurface({
    required ColorScheme c,
    required ProjectConfig project,
    required ProjectRepository repo,
    required ChannelRegistry registry,
    required List<String> enabledChannels,
    required Map<String, OnlineStatusSnapshot> onlineStatuses,
    required Map<String, ChannelLiveProgress> channelProgress,
    required bool isRunning,
  }) {
    if (enabledChannels.isEmpty) {
      return StoreShipSurface(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '当前项目尚未启用任何发布渠道，请先前往「项目配置 → 渠道凭据」启用。',
                style: StoreShipTokens.body(c.mutedForeground),
              ),
            ),
            const SizedBox(width: 12),
            OutlineButton(
              size: ButtonSize.small,
              onPressed: () => context.go('/project'),
              child: const Text('去配置渠道'),
            ),
          ],
        ),
      );
    }

    final projectDir = repo.paths.projectDir(project.id);

    return StoreShipSurface(
      padding: const EdgeInsets.all(14),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: <Widget>[
          for (final chId in enabledChannels)
            Builder(
              builder: (BuildContext context) {
                final plugin = registry.byId(chId);
                if (plugin == null) return const SizedBox.shrink();
                final online = onlineStatuses[chId];
                final isAuditingLocked = _mode == PublishMode.publish &&
                    plugin.requiresMarketUpload &&
                    online != null &&
                    online.queryState == QueryState.success &&
                    online.auditStatus == AuditStatus.auditing;
                final selected = _mode == PublishMode.packageOnly
                    ? _packageSelectedChannels.contains(chId)
                    : (!isAuditingLocked && !_excludedChannels.contains(chId));
                final credErrors = plugin.validateCredentials(
                  project.channelFor(chId),
                  projectDir,
                );
                final onShelfBadge = (_mode == PublishMode.publish &&
                        plugin.requiresMarketUpload &&
                        online != null &&
                        online.queryState == QueryState.success)
                    ? (online.onShelfVersionName.isNotEmpty
                        ? 'v${online.onShelfVersionName}'
                        : (online.onShelfVersionCode > 0
                            ? 'code ${online.onShelfVersionCode}'
                            : null))
                    : null;
                final live = channelProgress[chId];
                final (String? statusLine, Color statusColor, String? tooltipText) =
                    live != null
                        ? _channelLiveMeta(context: context, c: c, live: live)
                        : _channelOnlineMeta(
                            context: context,
                            c: c,
                            plugin: plugin,
                            credErrors: credErrors,
                            online: online,
                          );
                final isChannelActive = live != null &&
                    (live.phase == ChannelPhase.uploadingApk ||
                        live.phase == ChannelPhase.uploadingAssets ||
                        live.phase == ChannelPhase.submitting ||
                        live.phase == ChannelPhase.polling);

                final chip = Opacity(
                  opacity: isAuditingLocked ? 0.72 : 1.0,
                  child: StoreShipPressable(
                    onTap: (isRunning || isAuditingLocked)
                        ? null
                        : () {
                            setState(() {
                              if (_mode == PublishMode.packageOnly) {
                                if (selected) {
                                  _packageSelectedChannels.remove(chId);
                                } else {
                                  _packageSelectedChannels.add(chId);
                                }
                              } else {
                                if (selected) {
                                  _excludedChannels.add(chId);
                                } else {
                                  _excludedChannels.remove(chId);
                                }
                              }
                            });
                          },
                    scaleDown: 0.98,
                    child: AnimatedContainer(
                      duration: StoreShipTokens.fast,
                      curve: StoreShipTokens.easeOut,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? c.primary.withValues(alpha: 0.08)
                            : c.muted.withValues(alpha: 0.45),
                        borderRadius:
                            BorderRadius.circular(StoreShipTokens.radiusSm),
                        border: Border.all(
                          color: live?.phase == ChannelPhase.failed
                              ? c.destructive.withValues(alpha: 0.45)
                              : (selected
                                  ? c.primary.withValues(alpha: 0.45)
                                  : c.border),
                          width: 0.75,
                        ),
                      ),
                      child: IntrinsicWidth(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  isAuditingLocked
                                      ? LucideIcons.clock
                                      : (selected
                                          ? LucideIcons.circleCheck
                                          : LucideIcons.circle),
                                  size: 14.5,
                                  color: isAuditingLocked
                                      ? context.ssAmber
                                      : (selected
                                          ? c.primary
                                          : c.mutedForeground),
                                ),
                              const SizedBox(width: 7),
                              Text(
                                plugin.displayName,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: selected
                                      ? c.foreground
                                      : c.mutedForeground,
                                ),
                              ),
                              if (onShelfBadge != null) ...<Widget>[
                                const SizedBox(width: 8),
                                Text(
                                  onShelfBadge,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: c.mutedForeground,
                                    fontFeatures: StoreShipTokens.tabularNums,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          if (statusLine != null) ...<Widget>[
                            const SizedBox(height: 3),
                            Padding(
                              padding: const EdgeInsets.only(left: 21.5),
                              child: Text(
                                statusLine,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: statusColor,
                                  fontFeatures: StoreShipTokens.tabularNums,
                                ),
                              ),
                            ),
                          ],
                          if (isChannelActive) ...<Widget>[
                            const SizedBox(height: 5),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: LinearProgressIndicator(
                                value: live.progress?.clamp(0.0, 1.0),
                                minHeight: 3,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                );

                if (tooltipText == null) return chip;
                return Tooltip(
                  tooltip: TooltipContainer(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: Text(
                        tooltipText,
                        style: const TextStyle(fontSize: 12, height: 1.4),
                      ),
                    ),
                  ).call,
                  child: chip,
                );
              },
            ),
        ],
      ),
    );
  }

  (String?, Color, String?) _channelLiveMeta({
    required BuildContext context,
    required ColorScheme c,
    required ChannelLiveProgress live,
  }) {
    final pct = live.progress != null
        ? ' ${(live.progress! * 100).toStringAsFixed(0)}%'
        : '';
    final (String text, Color color) = switch (live.phase) {
      ChannelPhase.queued => ('排队中', c.mutedForeground),
      ChannelPhase.uploadingApk => ('上传 APK$pct', c.primary),
      ChannelPhase.uploadingAssets => ('上传素材$pct', c.primary),
      ChannelPhase.submitting => ('提交审核...', c.primary),
      ChannelPhase.polling => ('确认状态...', c.primary),
      ChannelPhase.succeeded => ('已完成', context.ssEmerald),
      ChannelPhase.failed => ('失败', c.destructive),
      ChannelPhase.skipped => ('已跳过', context.ssAmber),
      ChannelPhase.cancelled => ('已取消', c.mutedForeground),
    };
    final tooltip = live.message.isNotEmpty ? live.message : null;
    return (text, color, tooltip);
  }

  (String?, Color, String?) _channelOnlineMeta({
    required BuildContext context,
    required ColorScheme c,
    required ChannelPlugin plugin,
    required List<String> credErrors,
    required OnlineStatusSnapshot? online,
  }) {
    if (_mode != PublishMode.publish || !plugin.requiresMarketUpload) {
      return (null, c.mutedForeground, null);
    }
    if (credErrors.isNotEmpty) {
      return ('缺凭据', c.destructive, '待完善：${credErrors.join("；")}');
    }
    if (online == null || online.queryState == QueryState.idle) {
      return ('未查询', c.mutedForeground, null);
    }
    if (online.queryState == QueryState.querying) {
      return ('查询中...', c.primary, null);
    }
    if (online.queryState == QueryState.failed) {
      return (
        '查询失败',
        c.destructive,
        online.errorMessage.isNotEmpty ? online.errorMessage : '线上状态查询失败',
      );
    }

    final onShelf = online.onShelfVersionName.isNotEmpty
        ? 'v${online.onShelfVersionName}'
        : (online.onShelfVersionCode > 0
            ? 'code ${online.onShelfVersionCode}'
            : '');
    final latest = online.versionName.isNotEmpty
        ? 'v${online.versionName}'
        : (online.versionCode > 0 ? 'code ${online.versionCode}' : '');

    final detailParts = <String>[
      if (onShelf.isNotEmpty) '线上版本：$onShelf (${online.onShelfVersionCode})',
      if (latest.isNotEmpty && online.versionCode != online.onShelfVersionCode)
        '最新版本：$latest (${online.versionCode})',
      if (online.message.isNotEmpty) online.message,
      if (online.updateTime.isNotEmpty) '更新于 ${online.updateTime}',
    ];
    final tooltip = detailParts.isEmpty ? null : detailParts.join('\n');

    return switch (online.auditStatus) {
      AuditStatus.approved => (
          '已上架',
          context.ssEmerald,
          tooltip,
        ),
      AuditStatus.auditing => (
          latest.isNotEmpty && online.versionCode != online.onShelfVersionCode
              ? '审核中 $latest'
              : '审核中',
          context.ssAmber,
          tooltip ?? '当前正在审核中，发布时将自动跳过',
        ),
      AuditStatus.rejected => (
          latest.isNotEmpty && online.versionCode != online.onShelfVersionCode
              ? '已驳回 $latest'
              : '已驳回',
          c.destructive,
          tooltip ?? '审核已驳回，请查看平台反馈',
        ),
      AuditStatus.offShelf => (
          '已下架',
          c.destructive,
          tooltip ?? '应用在市场处于下架或冻结状态，请前往开发者后台核查',
        ),
      AuditStatus.unknown => (
          '已同步',
          c.mutedForeground,
          tooltip,
        ),
    };
  }

  Widget _buildExecutionSurface({
    required ColorScheme c,
    required ReleaseRecord? release,
    required List<String> activeTargetChannels,
    required PreflightReport? runPreflight,
    required PublishRunState runState,
  }) {
    final errors = runPreflight?.errors ?? const <PreflightIssue>[];
    final warnings = runPreflight?.warnings ?? const <PreflightIssue>[];
    final canStart = !runState.isRunning &&
        release != null &&
        activeTargetChannels.isNotEmpty &&
        errors.isEmpty;

    return StoreShipSurface(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Preflight status summary
          if (release == null)
            const StatusPill(
              label: '等待导入基础 APK',
              tone: BadgeTone.neutral,
              icon: LucideIcons.info,
            )
          else if (errors.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                StatusPill(
                  label: '发现 ${errors.length} 项阻塞问题',
                  tone: BadgeTone.danger,
                  icon: LucideIcons.circleAlert,
                ),
                const SizedBox(height: 10),
                for (final issue in errors.take(4))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            LucideIcons.dot,
                            size: 14,
                            color: c.destructive,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            issue.message,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              color: c.foreground,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (errors.length > 4)
                  Text(
                    '还有 ${errors.length - 4} 项未展开…',
                    style: StoreShipTokens.meta(c.mutedForeground),
                  ),
              ],
            )
          else
            Row(
              children: <Widget>[
                const StatusPill(
                  label: '预检通过',
                  tone: BadgeTone.success,
                  icon: LucideIcons.check,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '已选 ${activeTargetChannels.length} 个渠道',
                    style: StoreShipTokens.meta(c.mutedForeground),
                  ),
                ),
              ],
            ),

          if (warnings.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            for (final w in warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        LucideIcons.triangleAlert,
                        size: 12,
                        color: context.ssAmber,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        w.message,
                        style: TextStyle(
                          fontSize: 12,
                          color: c.mutedForeground,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],

          // Live stage banner inside Execution Panel while running
          if (runState.isRunning) ...<Widget>[
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                StatusPill(
                  label: switch (runState.stage) {
                    PipelineStage.validating => '预检校验',
                    PipelineStage.preparingApk => '准备基础包',
                    PipelineStage.packaging => '生成渠道包',
                    PipelineStage.publishing => '队列发布中',
                    PipelineStage.finished => '流程结束',
                    null => '等待中',
                  },
                  tone: BadgeTone.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    runState.stageMessage,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: StoreShipTokens.meta(c.mutedForeground),
                  ),
                ),
              ],
            ),
          ],

          const SizedBox(height: 16),

          // Primary CTA
          if (runState.isRunning)
            DestructiveButton(
              onPressed: () =>
                  ref.read(publishControllerProvider.notifier).cancel(),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(LucideIcons.square, size: 14),
                  SizedBox(width: 6),
                  Text('取消当前任务'),
                ],
              ),
            )
          else ...<Widget>[
            PrimaryButton(
              onPressed: !canStart
                  ? null
                  : () async {
                      if (_mode == PublishMode.publish) {
                        await _saveNotes(release);
                      }
                      await ref
                          .read(publishControllerProvider.notifier)
                          .start(
                            mode: _mode,
                            targetChannels: activeTargetChannels,
                            outputDirOverride: _mode == PublishMode.packageOnly
                                ? _packageOutputDir
                                : null,
                          );
                    },
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    _mode == PublishMode.publish
                        ? LucideIcons.rocket
                        : LucideIcons.package,
                    size: 14.5,
                  ),
                  const SizedBox(width: 7),
                  Text(_mode == PublishMode.publish ? '开始发布' : '开始打渠道包'),
                ],
              ),
            ),
            if (release != null &&
                release.failedChannelIds.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              OutlineButton(
                onPressed: () =>
                    ref.read(publishControllerProvider.notifier).start(
                          mode: PublishMode.retryFailed,
                          targetChannels: release.failedChannelIds,
                        ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    const Icon(LucideIcons.rotateCcw, size: 13.5),
                    const SizedBox(width: 6),
                    Text('重试失败渠道 (${release.failedChannelIds.length})'),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildLogsSurface({
    required ColorScheme c,
    required PublishRunState runState,
  }) {
    return StoreShipSurface(
      padding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 220),
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: runState.logs.length,
          itemBuilder: (BuildContext context, int index) {
            final log = runState.logs[index];
            final color = switch (log.level) {
              LogLevel.error => c.destructive,
              LogLevel.warning => context.ssAmber,
              _ => c.mutedForeground,
            };
            final prefix = log.channelId != null ? '[${log.channelId}] ' : '';
            return Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                '${log.level.name.toUpperCase()} $prefix${log.message}',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.4,
                  fontFamily: 'monospace',
                  color: color,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _DraggableScreenshotStrip extends StatefulWidget {
  const _DraggableScreenshotStrip({
    required this.shots,
    required this.resolvePath,
    required this.disabled,
    required this.onReorder,
    required this.onPreview,
    required this.onDelete,
    required this.onAdd,
  });

  final List<String> shots;
  final String Function(String relPath) resolvePath;
  final bool disabled;
  final ValueChanged<List<String>> onReorder;
  final ValueChanged<int> onPreview;
  final ValueChanged<int> onDelete;
  final VoidCallback onAdd;

  @override
  State<_DraggableScreenshotStrip> createState() =>
      _DraggableScreenshotStripState();
}

class _DraggableScreenshotStripState extends State<_DraggableScreenshotStrip> {
  static const double _itemWidth = 88;
  static const double _itemHeight = 136;
  static const double _gap = 10;
  static const double _stride = _itemWidth + _gap;

  late List<String> _items = List<String>.from(widget.shots);
  String? _draggingId;
  double _dragLeft = 0;
  bool _pendingPersist = false;

  @override
  void didUpdateWidget(covariant _DraggableScreenshotStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_draggingId != null) return;
    if (_pendingPersist && _listEquals(_items, widget.shots)) {
      _pendingPersist = false;
      return;
    }
    if (!_pendingPersist && !_listEquals(_items, widget.shots)) {
      _items = List<String>.from(widget.shots);
    }
  }

  bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _startDrag(String id) {
    if (widget.disabled) return;
    final idx = _items.indexOf(id);
    if (idx < 0) return;
    setState(() {
      _draggingId = id;
      _dragLeft = idx * _stride;
    });
  }

  void _updateDrag(DragUpdateDetails details) {
    if (_draggingId == null) return;
    final maxLeft = (_items.length - 1) * _stride;
    final nextLeft = (_dragLeft + details.delta.dx).clamp(0.0, maxLeft);
    final currentIdx = _items.indexOf(_draggingId!);
    final targetIdx = (nextLeft / _stride).round().clamp(0, _items.length - 1);
    setState(() {
      _dragLeft = nextLeft;
      if (currentIdx >= 0 && targetIdx != currentIdx) {
        final moved = _items.removeAt(currentIdx);
        _items.insert(targetIdx, moved);
      }
    });
  }

  void _endDrag() {
    if (_draggingId == null) return;
    final changed = !_listEquals(_items, widget.shots);
    final snapshot = List<String>.unmodifiable(_items);
    setState(() {
      _draggingId = null;
      if (changed) _pendingPersist = true;
    });
    if (changed) {
      widget.onReorder(snapshot);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final showAdd = !widget.disabled && _items.length < 5;
    final totalSlots = _items.length + (showAdd ? 1 : 0);
    if (totalSlots == 0) {
      return const SizedBox.shrink();
    }
    final totalWidth = totalSlots == 0
        ? _itemWidth
        : totalSlots * _itemWidth + (totalSlots - 1) * _gap;

    // Render non-dragging items first, then the dragged item on top.
    final renderOrder = <String>[
      for (final id in _items)
        if (id != _draggingId) id,
      if (_draggingId != null && _items.contains(_draggingId)) _draggingId!,
    ];

    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: const <PointerDeviceKind>{
          PointerDeviceKind.touch,
          PointerDeviceKind.trackpad,
        },
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: totalWidth,
          height: _itemHeight + 8,
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              for (final id in renderOrder)
                _buildShotTile(context, c, id, _items.indexOf(id)),
              if (showAdd)
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  left: _items.length * _stride,
                  top: 4,
                  width: _itemWidth,
                  height: _itemHeight,
                  child: StoreShipPressable(
                    onTap: widget.disabled ? null : widget.onAdd,
                    scaleDown: 0.97,
                    builder:
                        (BuildContext context, bool hovered, bool pressed) {
                      return AnimatedContainer(
                        duration: StoreShipTokens.fast,
                        decoration: BoxDecoration(
                          color: hovered
                              ? c.muted
                              : c.muted.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: hovered
                                ? c.primary.withValues(alpha: 0.45)
                                : c.border,
                            width: 0.75,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          LucideIcons.plus,
                          size: 24,
                          color: hovered ? c.primary : c.mutedForeground,
                        ),
                      );
                    },
                    child: const SizedBox.shrink(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildShotTile(
    BuildContext context,
    ColorScheme c,
    String id,
    int index,
  ) {
    final isDragging = id == _draggingId;
    final abs = widget.resolvePath(id);

    final tile = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: widget.disabled ? null : (_) => _startDrag(id),
      onHorizontalDragUpdate: widget.disabled ? null : _updateDrag,
      onHorizontalDragEnd: widget.disabled ? null : (_) => _endDrag(),
      onHorizontalDragCancel: widget.disabled ? null : _endDrag,
      child: MouseRegion(
        cursor: widget.disabled
            ? SystemMouseCursors.basic
            : (isDragging
                ? SystemMouseCursors.grabbing
                : SystemMouseCursors.grab),
        child: AnimatedScale(
          scale: isDragging ? 1.04 : 1.0,
          duration: StoreShipTokens.fast,
          curve: StoreShipTokens.easeOut,
          child: Container(
            width: _itemWidth,
            height: _itemHeight,
            decoration: BoxDecoration(
              color: c.muted,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: isDragging ? c.primary.withValues(alpha: 0.5) : c.border,
                width: 0.75,
              ),
              boxShadow: isDragging
                  ? <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.16),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(8.25),
                  child: Image.file(
                    File(abs),
                    fit: BoxFit.cover,
                  ),
                ),
                Positioned(
                  bottom: 5,
                  right: 5,
                  child: GestureDetector(
                    onTap: () => widget.onPreview(index),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.28),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          LucideIcons.zoomIn,
                          size: 11,
                          color: Colors.white.withValues(alpha: 0.85),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 5,
                  right: 5,
                  child: GestureDetector(
                    onTap: widget.disabled
                        ? null
                        : () {
                            setState(() {
                              _items.removeAt(index);
                              _pendingPersist = true;
                            });
                            widget.onDelete(index);
                          },
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.28),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          LucideIcons.x,
                          size: 10.5,
                          color: Colors.white.withValues(alpha: 0.85),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return AnimatedPositioned(
      key: ValueKey<String>(id),
      duration: isDragging ? Duration.zero : const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      left: isDragging ? _dragLeft : index * _stride,
      top: 4,
      width: _itemWidth,
      height: _itemHeight,
      child: tile,
    );
  }
}
