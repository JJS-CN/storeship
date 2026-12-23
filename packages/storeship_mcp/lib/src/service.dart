import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:storeship_core/storeship_core.dart';

import 'errors.dart';
import 'jobs.dart';
import 'redaction.dart';
import 'tool_definitions.dart';
import 'validation.dart';

typedef ToolchainFactory = ApkToolchain Function(AppSettings settings);

typedef DoctorRunner = Future<DoctorReport> Function(AppSettings settings);

typedef StatusServiceFactory = StatusService Function(
  ProjectRepository repository,
  ChannelRegistry registry,
);

/// Task-oriented StoreShip MCP service.
///
/// Reuses `storeship_core` directly and never returns credential values,
/// passwords, tokens or keystore contents to MCP clients.
class StoreshipMcpService {
  StoreshipMcpService({
    required this.repository,
    required this.registry,
    ToolchainFactory? toolchainFactory,
    DoctorRunner? doctorRunner,
    StatusServiceFactory? statusServiceFactory,
  })  : _toolchainFactory = toolchainFactory ??
            ((settings) => ApkToolchain(ToolLocator(settings: settings))),
        _doctorRunner = doctorRunner ??
            ((settings) =>
                DoctorService(ToolLocator(settings: settings)).run()),
        _statusServiceFactory = statusServiceFactory ??
            ((repo, reg) => StatusService(repository: repo, registry: reg));

  final ProjectRepository repository;
  final ChannelRegistry registry;
  final ToolchainFactory _toolchainFactory;
  final DoctorRunner _doctorRunner;
  final StatusServiceFactory _statusServiceFactory;
  final JobManager jobManager = JobManager();
  final List<Map<String, dynamic>> _definitions = buildToolDefinitions();

  List<Map<String, dynamic>> get toolDefinitions => _definitions;

  Map<String, dynamic>? definitionFor(String name) {
    for (final def in _definitions) {
      if (def['name'] == name) return def;
    }
    return null;
  }

  Future<Map<String, dynamic>> callTool(
    String name,
    Map<String, dynamic> arguments,
    ToolCallContext context,
  ) async {
    final definition = definitionFor(name);
    if (definition == null) {
      throw ToolException('unknown_tool', '未知工具: $name');
    }
    final redactor = Redactor.fromRepository(repository);
    try {
      final schema = Map<String, dynamic>.from(
        definition['inputSchema'] as Map,
      );
      final errors = validateArguments(schema, arguments);
      if (errors.isNotEmpty) {
        throw ToolException(
          'invalid_input',
          errors.join('；'),
          details: <String, dynamic>{'validationErrors': errors},
        );
      }
      switch (name) {
        case 'doctor':
          return await _doctor(arguments, redactor);
        case 'projects_list':
          return _projectsList(arguments, redactor);
        case 'projects_get':
          return _projectsGet(arguments, redactor);
        case 'apk_inspect':
          return await _apkInspect(arguments, redactor);
        case 'preflight_check':
          return await _preflightCheck(arguments, redactor);
        case 'status_query':
          return await _statusQuery(arguments, redactor);
        case 'package_channels':
          return await _packageChannels(arguments, redactor);
        case 'publish':
          return _publish(arguments, redactor, context);
        case 'job_status':
          return _jobStatus(arguments);
        case 'job_cancel':
          return _jobCancel(arguments);
        case 'releases_list':
          return _releasesList(arguments, redactor);
        case 'releases_get':
          return _releasesGet(arguments, redactor);
        default:
          throw ToolException('unknown_tool', '未知工具: $name');
      }
    } on ToolException catch (e) {
      throw e.redacted(redactor.redactText);
    } catch (e) {
      throw ToolException('tool_error', redactor.redactText(e.toString()));
    }
  }

  // ---------------------------------------------------------------------------
  // doctor / projects / apk
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _doctor(
    Map<String, dynamic> args,
    Redactor redactor,
  ) async {
    var settings = repository.loadSettings();
    final toolsDir = _optionalString(args, 'toolsDir');
    final javaPath = _optionalString(args, 'javaPath');
    if (toolsDir != null || javaPath != null) {
      settings = settings.copyWith(
        toolsDir: toolsDir ?? settings.toolsDir,
        javaPath: javaPath ?? settings.javaPath,
      );
    }
    final report = await _doctorRunner(settings);
    return redactor.sanitizeMap(report.toJson());
  }

  Map<String, dynamic> _projectsList(
    Map<String, dynamic> args,
    Redactor redactor,
  ) {
    final query = (args['query'] as String? ?? '').trim().toLowerCase();
    final projects = repository.listProjects().where((project) {
      if (query.isEmpty) return true;
      return project.id.toLowerCase().contains(query) ||
          project.name.toLowerCase().contains(query) ||
          project.packageName.toLowerCase().contains(query);
    }).toList();
    final items = projects.map((project) {
      final readiness = <String, dynamic>{};
      for (final channelId in project.enabledChannelIds) {
        final plugin = registry.byId(channelId);
        if (plugin == null) {
          readiness[channelId] = <String, dynamic>{
            'ready': false,
            'known': false,
            'missingFields': <String>[],
          };
          continue;
        }
        final status = _channelStatus(plugin, project, channelId);
        readiness[channelId] = <String, dynamic>{
          'ready': status.errors.isEmpty,
          'known': true,
          'missingFields': status.missingRequiredFields,
        };
      }
      return redactor.sanitizeMap(<String, dynamic>{
        'id': project.id,
        'name': project.name,
        'packageName': project.packageName,
        'enabledChannels': project.enabledChannelIds,
        'credentialReadiness': readiness,
      });
    }).toList();
    return <String, dynamic>{
      'count': items.length,
      'projects': items,
    };
  }

  Map<String, dynamic> _projectsGet(
    Map<String, dynamic> args,
    Redactor redactor,
  ) {
    final project = _resolveProject(_requireString(args, 'project'));
    final projectDir = repository.paths.projectDir(project.id);
    final channels = <String, dynamic>{};
    for (final plugin in registry.all) {
      final entry = project.channelFor(plugin.id);
      final status = _channelStatus(plugin, project, plugin.id);
      channels[plugin.id] = redactor.sanitizeMap(<String, dynamic>{
        'channelId': plugin.id,
        'displayName': plugin.displayName,
        'enabled': entry.enabled,
        'requiresMarketUpload': plugin.requiresMarketUpload,
        'ready': status.errors.isEmpty,
        'fields': status.fields,
        'validationErrors': status.errors,
      });
    }
    final signing = project.signing;
    final keystoreConfigured = signing.keystoreFile.trim().isNotEmpty;
    final keystorePath = keystoreConfigured
        ? repository.paths.resolveProjectPath(project.id, signing.keystoreFile)
        : '';
    final keystoreExists =
        keystoreConfigured && File(keystorePath).existsSync();
    final checker = PreflightChecker(
      paths: repository.paths,
      registry: registry,
    );
    final configReport = checker.checkProjectConfig(project);
    final result = <String, dynamic>{
      'id': project.id,
      'name': project.name,
      'packageName': project.packageName,
      'packageNameValid': isValidAndroidPackageName(project.packageName),
      'defaultOutputDir': project.defaultOutputDir,
      'avatarConfigured': project.avatarFile.trim().isNotEmpty &&
          repository.hasValidAvatar(project),
      'signing': <String, dynamic>{
        'complete': signing.isComplete,
        'keystoreConfigured': keystoreConfigured,
        'keystoreExists': keystoreExists,
        'keystoreFile': signing.keystoreFile,
        'keyAlias': signing.keyAlias,
        'storePasswordConfigured':
            signing.resolvedStorePassword().trim().isNotEmpty,
        'keyPasswordConfigured':
            signing.resolvedKeyPassword().trim().isNotEmpty,
      },
      'channels': channels,
      'enabledChannels': project.enabledChannelIds,
      'configIssues': configReport.issues
          .map((issue) => redactor.sanitizeMap(issue.toJson()))
          .toList(growable: false),
      'projectDir': projectDir,
    };
    return redactor.sanitizeMap(result);
  }

  Future<Map<String, dynamic>> _apkInspect(
    Map<String, dynamic> args,
    Redactor redactor,
  ) async {
    final apkPath = _normalizeExistingFile(
      _requireString(args, 'apkPath'),
      'apkPath',
    );
    final projectArg = _optionalString(args, 'project');
    final project = projectArg == null ? null : _resolveProject(projectArg);
    final settings = repository.loadSettings();
    final toolchain = _toolchainFactory(settings);
    final meta = await toolchain.inspectApk(apkPath);
    final result = meta.toJson();
    if (project != null) {
      result['packageMatches'] = meta.packageName == project.packageName;
      result['project'] = <String, dynamic>{
        'id': project.id,
        'name': project.name,
        'packageName': project.packageName,
      };
    }
    result['apkPath'] = apkPath;
    result.remove('sourcePath');
    return redactor.sanitizeMap(result);
  }

  // ---------------------------------------------------------------------------
  // preflight / status
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _preflightCheck(
    Map<String, dynamic> args,
    Redactor redactor,
  ) async {
    final project = _resolveProject(_requireString(args, 'project'));
    final versionCodeArg = args['versionCode'] as int?;
    final apkPathArg = _optionalString(args, 'apkPath');
    if ((versionCodeArg == null) == (apkPathArg == null)) {
      throw const ToolException(
        'invalid_input',
        '`versionCode` 与 `apkPath` 必须且只能提供一个',
      );
    }
    final channelArg = _validateChannels(_optionalStringList(args, 'channels'));
    final mode = _parsePreflightMode(_optionalString(args, 'mode'));
    final updateDescArg = args['updateDesc'] as String?;
    final screenshotsArg = args['screenshots'] is List
        ? _normalizeFileList(
            _optionalStringList(args, 'screenshots')!,
            'screenshots',
          )
        : null;
    final settings = repository.loadSettings();
    final toolchain = _toolchainFactory(settings);

    ReleaseRecord release;
    if (versionCodeArg != null) {
      final existing = repository.getRelease(project.id, versionCodeArg);
      if (existing == null) {
        throw ToolException(
          'release_not_found',
          '未找到版本记录: versionCode=$versionCodeArg',
        );
      }
      release = existing;
      if (updateDescArg != null || screenshotsArg != null) {
        release = release.copyWith(
          notes: release.notes.copyWith(
            updateDesc: updateDescArg ?? release.notes.updateDesc,
            screenshots: screenshotsArg ?? release.notes.screenshots,
          ),
        );
      }
    } else {
      final apkPath = _normalizeExistingFile(apkPathArg!, 'apkPath');
      final meta = await toolchain.inspectApk(apkPath);
      final existing = repository.getRelease(project.id, meta.versionCode);
      final now = DateTime.now().toUtc();
      final notes = (existing?.notes ?? const ReleaseNotes()).copyWith(
        updateDesc: updateDescArg ?? existing?.notes.updateDesc ?? '',
        screenshots:
            screenshotsArg ?? existing?.notes.screenshots ?? const <String>[],
      );
      release = (existing ??
              ReleaseRecord(
                versionCode: meta.versionCode,
                versionName: meta.versionName,
                createdAt: now,
                updatedAt: now,
              ))
          .copyWith(
        versionName: meta.versionName,
        updatedAt: now,
        apk: meta.copyWith(iconFile: existing?.apk.iconFile ?? meta.iconFile),
        notes: notes,
      );
    }

    List<String> targetChannels;
    if (channelArg != null) {
      targetChannels = channelArg;
    } else if (mode == PublishMode.retryFailed) {
      targetChannels = release.failedChannelIds;
    } else {
      targetChannels = project.enabledChannelIds;
    }

    var statusSource = 'none';
    var onlineStatuses = <String, OnlineStatusSnapshot>{};
    if (mode != PublishMode.packageOnly) {
      final refresh = args['refreshStatus'] == true;
      if (refresh) {
        statusSource = 'refreshed';
        final service = _statusServiceFactory(repository, registry);
        onlineStatuses = await service.queryChannels(
          project: project,
          channelIds: targetChannels,
          forceRefresh: true,
        );
      } else {
        statusSource = 'cache';
        onlineStatuses = repository.loadRuntimeCache(project.id).onlineStatuses;
      }
    }

    final context = PublishContext(
      project: project,
      projectDir: repository.paths.projectDir(project.id),
      release: release,
      releaseDir: repository.paths.releaseDir(project.id, release.versionCode),
      mode: mode,
      targetChannels: targetChannels,
      concurrency: settings.defaultConcurrency,
      outputDir: project.defaultOutputDir,
      outputNamingTemplate: settings.outputNamingTemplate,
      forceOlderVersion: args['forceOlderVersion'] == true,
    );
    final checker = PreflightChecker(
      paths: repository.paths,
      registry: registry,
    );
    final report = checker.checkRun(
      context: context,
      onlineStatuses: onlineStatuses,
    );
    final issues = report.issues
        .map((issue) => redactor.sanitizeMap(issue.toJson()))
        .toList(growable: false);
    return redactor.sanitizeMap(<String, dynamic>{
      'projectId': project.id,
      'projectName': project.name,
      'packageName': project.packageName,
      'versionCode': release.versionCode,
      'versionName': release.versionName,
      'mode': _modeName(mode),
      'targetChannels': targetChannels,
      'ok': !report.hasErrors,
      'hasErrors': report.hasErrors,
      'hasWarnings': report.hasWarnings,
      'counts': <String, dynamic>{
        'error': report.errors.length,
        'warning': report.warnings.length,
      },
      'issues': issues,
      'statusSource': statusSource,
      'refreshStatus': args['refreshStatus'] == true,
      'dryRun': true,
      'channelLimitations': <String, dynamic>{
        for (final ch in targetChannels)
          if (channelLimitations[ch] != null) ch: channelLimitations[ch],
      },
    });
  }

  Future<Map<String, dynamic>> _statusQuery(
    Map<String, dynamic> args,
    Redactor redactor,
  ) async {
    final project = _resolveProject(_requireString(args, 'project'));
    final channels = _validateChannels(_optionalStringList(args, 'channels'));
    final refresh = args['refresh'] == true;
    final referenceVersionCode = args['referenceVersionCode'] as int?;
    final service = _statusServiceFactory(repository, registry);
    final snapshots = await service.queryChannels(
      project: project,
      channelIds: channels,
      forceRefresh: refresh,
      referenceVersionCode: referenceVersionCode,
    );
    final channelMap = <String, dynamic>{};
    for (final entry in snapshots.entries) {
      final snap = entry.value;
      final safe = redactor.sanitizeMap(snap.toJson());
      safe['fresh'] = snap.isFresh();
      safe['limitations'] = channelLimitations[entry.key] ?? const <String>[];
      channelMap[entry.key] = safe;
    }
    return redactor.sanitizeMap(<String, dynamic>{
      'projectId': project.id,
      'projectName': project.name,
      'packageName': project.packageName,
      'refreshed': refresh,
      'queriedAt': DateTime.now().toUtc().toIso8601String(),
      'channels': channelMap,
    });
  }

  // ---------------------------------------------------------------------------
  // package_channels
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _packageChannels(
    Map<String, dynamic> args,
    Redactor redactor,
  ) async {
    final project = _resolveProject(_requireString(args, 'project'));
    final apkPath =
        _normalizeExistingFile(_requireString(args, 'apkPath'), 'apkPath');
    final channelArg = _validateChannels(_optionalStringList(args, 'channels'));
    final outputDirArg = _optionalString(args, 'outputDir');
    final namingArg = _optionalString(args, 'namingTemplate');
    final settings = repository.loadSettings();
    final toolchain = _toolchainFactory(settings);

    final tempDir = await Directory.systemTemp.createTemp('storeship_mcp_pkg_');
    ReleaseRecord release;
    try {
      final meta = await toolchain.inspectApk(
        apkPath,
        iconOutputPath: p.join(tempDir.path, 'icon.png'),
      );
      if (meta.packageName != project.packageName) {
        throw ToolException(
          'package_mismatch',
          'APK 包名不匹配：项目配置为 ${project.packageName}，实际为 ${meta.packageName}',
        );
      }
      release = await _persistPreparedRelease(
        project: project,
        meta: meta,
        updateDescArg: null,
        screenshotSourcePaths: null,
      );
    } finally {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }

    final targetChannels = channelArg ?? project.enabledChannelIds;
    if (targetChannels.isEmpty) {
      throw const ToolException(
        'invalid_input',
        '没有可打包的目标渠道，请启用项目渠道或显式传入 channels',
      );
    }
    final outputDir = (outputDirArg != null && outputDirArg.trim().isNotEmpty)
        ? outputDirArg.trim()
        : project.defaultOutputDir;
    final namingTemplate = (namingArg != null && namingArg.trim().isNotEmpty)
        ? namingArg.trim()
        : settings.outputNamingTemplate;
    final context = PublishContext(
      project: project,
      projectDir: repository.paths.projectDir(project.id),
      release: release,
      releaseDir: repository.paths.releaseDir(project.id, release.versionCode),
      mode: PublishMode.packageOnly,
      targetChannels: targetChannels,
      concurrency: settings.defaultConcurrency,
      outputDir: outputDir,
      outputNamingTemplate: namingTemplate,
    );
    final pipeline = PublishPipeline(
      repository: repository,
      registry: registry,
      toolchain: toolchain,
    );
    PipelineFinishedEvent? finished;
    final logs = <Map<String, dynamic>>[];
    await for (final event in pipeline.run(context)) {
      if (event is PipelineLogEvent) {
        final safeMessage = redactor.redactText(event.message);
        if (logs.length < 100) {
          logs.add(<String, dynamic>{
            'level': event.level.name,
            if (event.channelId != null) 'channelId': event.channelId,
            'message': safeMessage,
          });
        }
      } else if (event is PipelineFinishedEvent) {
        finished = event;
      }
    }
    final persisted = repository.getRelease(project.id, release.versionCode) ??
        finished?.release ??
        release;
    final succeeded = finished?.succeededChannels ?? const <String>[];
    final failed = finished?.failedChannels ?? targetChannels;
    final skipped = finished?.skippedChannels ?? const <String>[];
    final result = redactor.sanitizeMap(<String, dynamic>{
      'projectId': project.id,
      'versionCode': release.versionCode,
      'versionName': release.versionName,
      'mode': 'package_only',
      'ok': finished?.isAllSuccess ?? false,
      'originalApk': apkPath,
      'outputDir': outputDir.isNotEmpty
          ? outputDir
          : repository.paths.releaseExportsDir(
              project.id,
              release.versionCode,
            ),
      'succeededChannels': succeeded,
      'failedChannels': failed,
      'skippedChannels': skipped,
      'channels': targetChannels.map((chId) {
        final record = persisted.channelResults[chId];
        return <String, dynamic>{
          'channelId': chId,
          'status': record?.status.name ?? 'pending',
          'exportedApkPath': record?.exportedApkPath ?? '',
          'channelApkFile': record?.channelApkFile ?? '',
          'errorMessage': redactor.redactText(record?.errorMessage ?? ''),
        };
      }).toList(growable: false),
      'logs': logs,
    });
    return result;
  }

  // ---------------------------------------------------------------------------
  // publish job + job_status / job_cancel
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _publish(
    Map<String, dynamic> args,
    Redactor redactor,
    ToolCallContext context,
  ) {
    final project = _resolveProject(_requireString(args, 'project'));
    final apkPath =
        _normalizeExistingFile(_requireString(args, 'apkPath'), 'apkPath');
    final channelArg = _validateChannels(_optionalStringList(args, 'channels'));
    final mode = _parsePublishMode(_optionalString(args, 'mode'));
    final dryRun = args['dryRun'] is bool ? args['dryRun'] as bool : true;
    final confirm = args['confirm'] == true;
    if (!dryRun && !confirm) {
      throw const ToolException(
        'confirmation_required',
        '真正发布（dryRun=false）必须显式传入 confirm=true，表示用户已二次确认；建议先使用默认 dryRun=true 完成预检。',
      );
    }
    final updateDescArg = args['updateDesc'] as String?;
    final screenshotsArg = args['screenshots'] is List
        ? _normalizeFileList(
            _optionalStringList(args, 'screenshots')!,
            'screenshots',
          )
        : null;
    final concurrency = args['concurrency'] as int?;
    final refreshStatus = args['refreshStatus'] == true;
    final outputDirArg = _optionalString(args, 'outputDir');
    final namingArg = _optionalString(args, 'namingTemplate');

    final lockKey = '${project.id}:apk:$apkPath';
    if (!jobManager.tryLock(lockKey)) {
      throw const ToolException(
        'already_running',
        '该项目/APK 已有正在运行的发布任务，请先查询 job_status 或等待完成',
      );
    }
    final ownedLocks = <String>{lockKey};
    final job = jobManager.create(
      projectId: project.id,
      mode: _modeName(mode),
      dryRun: dryRun,
      redactor: redactor,
      ownedLocks: ownedLocks,
      onProgress: context.emitProgress,
    );
    unawaited(
      Future<void>.delayed(
        Duration.zero,
        () => _runPublishJob(
          job: job,
          project: project,
          apkPath: apkPath,
          channels: channelArg,
          mode: mode,
          dryRun: dryRun,
          updateDescArg: updateDescArg,
          screenshotsArg: screenshotsArg,
          concurrency: concurrency,
          refreshStatus: refreshStatus,
          outputDirArg: outputDirArg,
          namingArg: namingArg,
        ),
      ),
    );
    return <String, dynamic>{
      'jobId': job.id,
      'state': job.state.name,
      'dryRun': dryRun,
      'mode': _modeName(mode),
      'projectId': project.id,
      'projectName': project.name,
      'message': dryRun
          ? '已创建 dry-run 预检任务，请通过 job_status 查询结果'
          : '已创建发布任务，请通过 job_status 查询进度，必要时用 job_cancel 取消',
    };
  }

  Future<void> _runPublishJob({
    required PublishJob job,
    required ProjectConfig project,
    required String apkPath,
    required List<String>? channels,
    required PublishMode mode,
    required bool dryRun,
    required String? updateDescArg,
    required List<String>? screenshotsArg,
    required int? concurrency,
    required bool refreshStatus,
    required String? outputDirArg,
    required String? namingArg,
  }) async {
    try {
      job.markRunning();
      if (job.cancelToken.isCancelled) {
        job.complete(
          finalState: JobState.cancelled,
          finalStage: 'cancelled',
          finalMessage: '任务在开始前已取消',
        );
        return;
      }
      job.updateStage('inspecting_apk', '检查 APK 元数据与包名...');
      final settings = repository.loadSettings();
      final toolchain = _toolchainFactory(settings);
      final tempDir =
          await Directory.systemTemp.createTemp('storeship_mcp_publish_');
      late final ReleaseRecord release;
      try {
        final meta = await toolchain.inspectApk(
          apkPath,
          iconOutputPath: p.join(tempDir.path, 'icon.png'),
        );
        if (meta.packageName != project.packageName) {
          throw ToolException(
            'package_mismatch',
            'APK 包名不匹配：项目配置为 ${project.packageName}，实际为 ${meta.packageName}',
          );
        }
        job.setVersion(meta.versionCode, meta.versionName);
        final releaseKey = '${project.id}:v${meta.versionCode}';
        if (!jobManager.tryLock(releaseKey)) {
          throw const ToolException(
            'already_running',
            '该项目该版本已有正在运行的发布任务，已拒绝重复提交',
          );
        }
        job.ownedLocks.add(releaseKey);
        job.updateStage('preparing_release', '准备发布记录与素材...');
        release = await _persistPreparedRelease(
          project: project,
          meta: meta,
          updateDescArg: updateDescArg,
          screenshotSourcePaths: screenshotsArg,
        );
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }

      if (job.cancelToken.isCancelled) {
        job.complete(
          finalState: JobState.cancelled,
          finalStage: 'cancelled',
          finalMessage: '任务已取消',
        );
        return;
      }

      List<String> targetChannels;
      if (channels != null) {
        targetChannels = channels;
      } else if (mode == PublishMode.retryFailed) {
        targetChannels = release.failedChannelIds;
        if (targetChannels.isEmpty) {
          throw const ToolException(
            'no_failed_channels',
            '该版本没有失败渠道可供重试',
          );
        }
      } else {
        targetChannels = project.enabledChannelIds;
      }

      var onlineStatuses =
          repository.loadRuntimeCache(project.id).onlineStatuses;
      if (refreshStatus && mode != PublishMode.packageOnly) {
        job.updateStage('refreshing_status', '强制刷新目标渠道线上状态...');
        final statusService = _statusServiceFactory(repository, registry);
        onlineStatuses = await statusService.queryChannels(
          project: project,
          channelIds: targetChannels,
          forceRefresh: true,
          cancelToken: job.cancelToken,
        );
      }
      if (job.cancelToken.isCancelled) {
        job.complete(
          finalState: JobState.cancelled,
          finalStage: 'cancelled',
          finalMessage: '任务已取消',
        );
        return;
      }

      final outputDir = (outputDirArg != null && outputDirArg.trim().isNotEmpty)
          ? outputDirArg.trim()
          : project.defaultOutputDir;
      final namingTemplate = (namingArg != null && namingArg.trim().isNotEmpty)
          ? namingArg.trim()
          : settings.outputNamingTemplate;
      final context = PublishContext(
        project: project,
        projectDir: repository.paths.projectDir(project.id),
        release: release,
        releaseDir:
            repository.paths.releaseDir(project.id, release.versionCode),
        mode: mode,
        targetChannels: targetChannels,
        concurrency: concurrency ?? settings.defaultConcurrency,
        outputDir: outputDir,
        outputNamingTemplate: namingTemplate,
        dryRun: dryRun,
      );
      final pipeline = PublishPipeline(
        repository: repository,
        registry: registry,
        toolchain: toolchain,
      );
      PipelineFinishedEvent? finished;
      await for (final event in pipeline.run(
        context,
        onlineStatuses: onlineStatuses,
        cancelToken: job.cancelToken,
      )) {
        switch (event) {
          case StageChangedEvent(:final stage, :final message):
            job.updateStage(stage.name, message);
          case ChannelProgressEvent(
              :final channelId,
              :final phase,
              :final message,
              :final progress,
              :final sentBytes,
              :final totalBytes,
            ):
            job.updateChannel(
              channelId,
              phase: phase.name,
              message: message,
              progress: progress,
              sentBytes: sentBytes,
              totalBytes: totalBytes,
            );
          case PipelineLogEvent(:final level, :final channelId, :final message):
            job.addLog(level.name, message, channelId: channelId);
          case PipelineFinishedEvent():
            finished = event;
        }
      }

      if (finished == null) {
        job.fail('publish_error', '发布流水线未返回最终结果');
        return;
      }
      final persisted =
          repository.getRelease(project.id, release.versionCode) ??
              finished.release;
      final result = <String, dynamic>{
        'projectId': project.id,
        'versionCode': release.versionCode,
        'versionName': release.versionName,
        'mode': _modeName(mode),
        'dryRun': dryRun,
        'succeededChannels': finished.succeededChannels,
        'failedChannels': finished.failedChannels,
        'skippedChannels': finished.skippedChannels,
        'cancelled': finished.cancelled,
        'isAllSuccess': finished.isAllSuccess,
        'channelResults': _channelResultsFor(
          persisted,
          targetChannels,
          job.redactor,
        ),
      };
      if (finished.cancelled || job.cancelToken.isCancelled) {
        job.complete(
          finalState: JobState.cancelled,
          finalStage: 'cancelled',
          finalMessage: '发布任务已取消',
          finalResult: result,
        );
      } else if (finished.isAllSuccess) {
        job.complete(
          finalState: JobState.succeeded,
          finalStage: 'finished',
          finalMessage: dryRun ? 'Dry-run 预检完成' : '发布流程完成',
          finalResult: result,
        );
      } else {
        final failedList = finished.failedChannels;
        final summary = failedList.isEmpty
            ? '发布未全部成功'
            : '发布未全部成功，失败渠道: ${failedList.join(", ")}';
        job.complete(
          finalState: JobState.failed,
          finalStage: 'failed',
          finalMessage: summary,
          finalResult: result,
          code: 'publish_failed',
          error: summary,
        );
      }
    } on ToolException catch (e) {
      job.fail(e.code, e.message);
    } catch (e) {
      job.fail('publish_error', e.toString());
    } finally {
      jobManager.unlockAll(job.ownedLocks);
    }
  }

  Map<String, dynamic> _jobStatus(Map<String, dynamic> args) {
    final jobId = _requireString(args, 'jobId');
    final job = jobManager.byId(jobId);
    if (job == null) {
      throw ToolException('job_not_found', '未找到任务: $jobId');
    }
    return job.snapshot();
  }

  Map<String, dynamic> _jobCancel(Map<String, dynamic> args) {
    final jobId = _requireString(args, 'jobId');
    final job = jobManager.byId(jobId);
    if (job == null) {
      throw ToolException('job_not_found', '未找到任务: $jobId');
    }
    if (job.isTerminal) {
      return <String, dynamic>{
        'jobId': job.id,
        'state': job.state.name,
        'cancelRequested': false,
        'alreadyFinished': true,
        'message': '任务已结束，无需取消',
      };
    }
    job.requestCancel();
    return <String, dynamic>{
      'jobId': job.id,
      'state': job.state.name,
      'cancelRequested': true,
      'alreadyFinished': false,
      'message': '已请求取消，最终状态请通过 job_status 查询',
    };
  }

  Future<Map<String, dynamic>> waitForJob(String jobId) async {
    final job = jobManager.byId(jobId);
    if (job == null) {
      throw ToolException('job_not_found', '未找到任务: $jobId');
    }
    await job.done;
    return job.snapshot();
  }

  // ---------------------------------------------------------------------------
  // releases
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _releasesList(
    Map<String, dynamic> args,
    Redactor redactor,
  ) {
    final project = _resolveProject(_requireString(args, 'project'));
    final limit = args['limit'] as int? ?? 50;
    final releases = repository.listReleases(project.id);
    final selected = releases.take(limit).toList(growable: false);
    return redactor.sanitizeMap(<String, dynamic>{
      'projectId': project.id,
      'projectName': project.name,
      'packageName': project.packageName,
      'total': releases.length,
      'releases': selected
          .map((release) => _releaseSummary(release, redactor))
          .toList(growable: false),
    });
  }

  Map<String, dynamic> _releasesGet(
    Map<String, dynamic> args,
    Redactor redactor,
  ) {
    final project = _resolveProject(_requireString(args, 'project'));
    final versionCode = _requireInt(args, 'versionCode');
    final release = repository.getRelease(project.id, versionCode);
    if (release == null) {
      throw ToolException(
        'release_not_found',
        '未找到版本记录: versionCode=$versionCode',
      );
    }
    final raw = release.toJson();
    raw['projectId'] = project.id;
    raw['projectName'] = project.name;
    raw['packageName'] = project.packageName;
    return redactor.sanitizeMap(raw);
  }

  Map<String, dynamic> _releaseSummary(
    ReleaseRecord release,
    Redactor redactor,
  ) {
    final channelResults = <String, dynamic>{};
    release.channelResults.forEach((channelId, record) {
      channelResults[channelId] = <String, dynamic>{
        'status': record.status.name,
        'attemptCount': record.attemptCount,
        'errorMessage': redactor.redactText(record.errorMessage),
        if (record.submittedAt != null)
          'submittedAt': record.submittedAt!.toUtc().toIso8601String(),
        'exportedApkPath': record.exportedApkPath,
      };
    });
    return <String, dynamic>{
      'versionCode': release.versionCode,
      'versionName': release.versionName,
      'releaseType': release.releaseType.name,
      'createdAt': release.createdAt.toUtc().toIso8601String(),
      'updatedAt': release.updatedAt.toUtc().toIso8601String(),
      'submittedCount': release.submittedCount,
      'failedCount': release.failedCount,
      'failedChannelIds': release.failedChannelIds,
      'apk': <String, dynamic>{
        'packageName': release.apk.packageName,
        'versionName': release.apk.versionName,
        'versionCode': release.apk.versionCode,
        'sha256': release.apk.sha256,
        'fileSize': release.apk.fileSize,
        'abis': release.apk.abis,
      },
      'notes': <String, dynamic>{
        'updateDesc': release.notes.updateDesc,
        'screenshotCount': release.notes.screenshots.length,
      },
      'channelResults': channelResults,
    };
  }

  // ---------------------------------------------------------------------------
  // helpers
  // ---------------------------------------------------------------------------

  Future<ReleaseRecord> _persistPreparedRelease({
    required ProjectConfig project,
    required ApkMetadata meta,
    required String? updateDescArg,
    required List<String>? screenshotSourcePaths,
  }) async {
    final existing = repository.getRelease(project.id, meta.versionCode);
    var relIcon = '';
    if (meta.iconFile.isNotEmpty && await File(meta.iconFile).exists()) {
      final dstIcon = p.join(
        repository.paths.releaseDir(project.id, meta.versionCode),
        'icon.png',
      );
      await File(dstIcon).parent.create(recursive: true);
      await File(meta.iconFile).copy(dstIcon);
      try {
        await File(meta.iconFile).delete();
      } catch (_) {
        // best-effort cleanup of temporary icon
      }
      relIcon = 'icon.png';
    }
    final previousReleases = repository
        .listReleases(project.id)
        .where((r) => r.versionCode < meta.versionCode)
        .toList();
    final prevIconMd5 =
        previousReleases.isNotEmpty ? previousReleases.first.apk.iconMd5 : '';
    final iconChanged = meta.iconMd5.isNotEmpty &&
        (prevIconMd5.isEmpty || prevIconMd5 != meta.iconMd5);

    final updateDesc = updateDescArg ?? existing?.notes.updateDesc ?? '';
    var screenshots = existing?.notes.screenshots ?? const <String>[];
    if (screenshotSourcePaths != null) {
      screenshots = await repository.importScreenshots(
        project.id,
        meta.versionCode,
        screenshotSourcePaths,
      );
    }
    final now = DateTime.now().toUtc();
    final release = (existing ??
            ReleaseRecord(
              versionCode: meta.versionCode,
              versionName: meta.versionName,
              createdAt: now,
              updatedAt: now,
            ))
        .copyWith(
      versionName: meta.versionName,
      updatedAt: now,
      apk: meta.copyWith(iconFile: relIcon),
      notes: (existing?.notes ?? const ReleaseNotes()).copyWith(
        updateDesc: updateDesc,
        screenshots: screenshots,
        iconChanged: iconChanged,
      ),
    );
    await repository.saveRelease(project.id, release);
    return release;
  }

  _ChannelStatus _channelStatus(
    ChannelPlugin plugin,
    ProjectConfig project,
    String channelId,
  ) {
    final entry = project.channelFor(channelId);
    final projectDir = repository.paths.projectDir(project.id);
    final fields = <Map<String, dynamic>>[];
    final missingRequired = <String>[];
    for (final schema in plugin.fieldSchemas) {
      final resolved = entry.value(schema.key).trim();
      var status = resolved.isEmpty ? 'missing' : 'configured';
      if (resolved.isNotEmpty && schema.type == ChannelFieldType.file) {
        final abs = p.isAbsolute(resolved)
            ? resolved
            : p.normalize(p.join(projectDir, resolved));
        if (!File(abs).existsSync()) status = 'invalid';
      }
      if (schema.required && status != 'configured') {
        missingRequired.add(schema.key);
      }
      fields.add(<String, dynamic>{
        'key': schema.key,
        'label': schema.label,
        'type': schema.type.name,
        'required': schema.required,
        'status': status,
      });
    }
    final errors = plugin.validateCredentials(entry, projectDir);
    return _ChannelStatus(
      fields: fields,
      errors: errors,
      missingRequiredFields: missingRequired,
    );
  }

  Map<String, dynamic> _channelResultsFor(
    ReleaseRecord release,
    List<String> targetChannels,
    Redactor redactor,
  ) {
    final ids = <String>{
      ...targetChannels,
      ...release.channelResults.keys,
    }.toList();
    final map = <String, dynamic>{};
    for (final chId in ids) {
      final record = release.channelResults[chId];
      map[chId] = <String, dynamic>{
        'channelId': chId,
        'status': record?.status.name ?? 'pending',
        'attemptCount': record?.attemptCount ?? 0,
        if (record?.submittedAt != null)
          'submittedAt': record!.submittedAt!.toUtc().toIso8601String(),
        if (record?.updatedAt != null)
          'updatedAt': record!.updatedAt!.toUtc().toIso8601String(),
        'errorMessage': redactor.redactText(record?.errorMessage ?? ''),
        'remoteReceipt': redactor.redactText(record?.remoteReceipt ?? ''),
        'exportedApkPath': record?.exportedApkPath ?? '',
        'channelApkFile': record?.channelApkFile ?? '',
      };
    }
    return map;
  }

  ProjectConfig _resolveProject(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      throw const ToolException('invalid_input', 'project 不能为空');
    }
    final project = repository.findProject(trimmed);
    if (project == null) {
      throw ToolException('project_not_found', '未找到项目: $trimmed');
    }
    return project;
  }

  List<String>? _validateChannels(List<String>? channels) {
    if (channels == null) return null;
    final known = registry.all.map((e) => e.id).join(', ');
    final seen = <String>{};
    final result = <String>[];
    for (final raw in channels) {
      final id = raw.trim();
      if (id.isEmpty) {
        throw const ToolException('invalid_input', 'channels 不能包含空值');
      }
      if (registry.byId(id) == null) {
        throw ToolException(
          'invalid_input',
          '未知渠道: $id（可用渠道: $known）',
        );
      }
      if (seen.add(id)) result.add(id);
    }
    if (result.isEmpty) {
      throw const ToolException('invalid_input', 'channels 不能为空数组');
    }
    return result;
  }

  String _normalizeExistingFile(String raw, String field) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw ToolException('invalid_input', '`$field` 不能为空');
    }
    final abs = p.normalize(p.absolute(trimmed));
    if (!File(abs).existsSync()) {
      throw ToolException('invalid_input', '`$field` 指向的文件不存在: $abs');
    }
    return abs;
  }

  List<String> _normalizeFileList(List<String> paths, String field) {
    return <String>[
      for (var i = 0; i < paths.length; i++)
        _normalizeExistingFile(paths[i], '$field[$i]'),
    ];
  }

  String _requireString(Map<String, dynamic> args, String key) {
    final value = args[key];
    if (value is String && value.trim().isNotEmpty) return value;
    throw ToolException('invalid_input', '缺少或非法参数 `$key`');
  }

  int _requireInt(Map<String, dynamic> args, String key) {
    final value = args[key];
    if (value is int) return value;
    throw ToolException('invalid_input', '缺少或非法参数 `$key`');
  }

  String? _optionalString(Map<String, dynamic> args, String key) {
    final value = args[key];
    if (value == null) return null;
    if (value is String) return value;
    throw ToolException('invalid_input', '`$key` 必须是字符串');
  }

  List<String>? _optionalStringList(Map<String, dynamic> args, String key) {
    final value = args[key];
    if (value == null) return null;
    if (value is List) {
      return value.map((e) => e.toString()).toList(growable: false);
    }
    throw ToolException('invalid_input', '`$key` 必须是字符串数组');
  }

  PublishMode _parsePreflightMode(String? raw) {
    switch (raw ?? 'publish') {
      case 'publish':
        return PublishMode.publish;
      case 'package_only':
        return PublishMode.packageOnly;
      case 'retry_failed':
        return PublishMode.retryFailed;
      default:
        throw ToolException('invalid_input', '非法 mode: $raw');
    }
  }

  PublishMode _parsePublishMode(String? raw) {
    switch (raw ?? 'publish') {
      case 'publish':
        return PublishMode.publish;
      case 'retry_failed':
        return PublishMode.retryFailed;
      default:
        throw ToolException('invalid_input', '非法 mode: $raw');
    }
  }

  String _modeName(PublishMode mode) {
    switch (mode) {
      case PublishMode.publish:
        return 'publish';
      case PublishMode.packageOnly:
        return 'package_only';
      case PublishMode.retryFailed:
        return 'retry_failed';
    }
  }
}

class _ChannelStatus {
  const _ChannelStatus({
    required this.fields,
    required this.errors,
    required this.missingRequiredFields,
  });

  final List<Map<String, dynamic>> fields;
  final List<String> errors;
  final List<String> missingRequiredFields;
}
