import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../channels/channel_http.dart';
import '../channels/channel_plugin.dart';
import '../channels/channel_registry.dart';
import '../domain/online_status.dart';
import '../domain/pipeline_event.dart';
import '../domain/release_record.dart';
import '../storage/project_repository.dart';
import '../tools/apk_toolchain.dart';
import '../tools/image_processor.dart';
import 'preflight_checker.dart';

/// Core release pipeline engine shared by Desktop GUI and CLI.
///
/// Guarantees:
/// - Never modifies or deletes the user's original APK.
/// - Isolates per-channel errors (catches both [Exception] and [Error]).
/// - Persists per-channel results to `release.yaml` after every channel finishes.
/// - Emits structured [PipelineEvent]s for real-time progress and logs.
class PublishPipeline {
  PublishPipeline({
    required this.repository,
    required this.registry,
    required this.toolchain,
    ChannelTokenStore? tokenStore,
  })  : tokenStore = tokenStore ?? RepositoryTokenStore(repository),
        preflightChecker = PreflightChecker(
          paths: repository.paths,
          registry: registry,
        );

  final ProjectRepository repository;
  final ChannelRegistry registry;
  final ApkToolchain toolchain;
  final ChannelTokenStore tokenStore;
  final PreflightChecker preflightChecker;

  Stream<PipelineEvent> run(
    PublishContext context, {
    Map<String, OnlineStatusSnapshot> onlineStatuses =
        const <String, OnlineStatusSnapshot>{},
    CancelToken? cancelToken,
  }) {
    final controller = StreamController<PipelineEvent>();
    final token = cancelToken ?? CancelToken();

    () async {
      try {
        await _execute(
          context,
          onlineStatuses: onlineStatuses,
          cancelToken: token,
          emit: controller.add,
        );
      } catch (err, st) {
        controller.add(
          PipelineLogEvent(
            timestamp: DateTime.now().toUtc(),
            level: LogLevel.error,
            message: '流水线异常终止: $err\n$st',
          ),
        );
        controller.add(
          PipelineFinishedEvent(
            timestamp: DateTime.now().toUtc(),
            release: context.release,
            succeededChannels: const <String>[],
            failedChannels: context.targetChannels,
            skippedChannels: const <String>[],
            cancelled: token.isCancelled,
          ),
        );
      } finally {
        await controller.close();
      }
    }();

    return controller.stream;
  }

  Future<void> _execute(
    PublishContext context, {
    required Map<String, OnlineStatusSnapshot> onlineStatuses,
    required CancelToken cancelToken,
    required void Function(PipelineEvent event) emit,
  }) async {
    var release = context.release;
    final paths = repository.paths;
    final project = context.project;
    final succeeded = <String>[];
    final failed = <String>[];
    final skipped = <String>[];

    void log(LogLevel level, String message, {String? channelId}) {
      emit(
        PipelineLogEvent(
          timestamp: DateTime.now().toUtc(),
          level: level,
          channelId: channelId,
          message: message,
        ),
      );
    }

    void stage(PipelineStage s, String message) {
      emit(
        StageChangedEvent(
          timestamp: DateTime.now().toUtc(),
          stage: s,
          message: message,
        ),
      );
    }

    // -------------------------------------------------------------------------
    // Stage 1: Validating
    // -------------------------------------------------------------------------
    stage(PipelineStage.validating, '执行前置校验...');
    final report = preflightChecker.checkRun(
      context: context,
      onlineStatuses: onlineStatuses,
    );
    for (final issue in report.issues) {
      log(
        issue.severity == CheckSeverity.error
            ? LogLevel.error
            : LogLevel.warning,
        issue.message,
      );
    }
    if (report.hasErrors) {
      final errSummary = report.errors.map((e) => e.message).join('；');
      stage(PipelineStage.finished, '前置校验未通过');
      emit(
        PipelineFinishedEvent(
          timestamp: DateTime.now().toUtc(),
          release: release,
          succeededChannels: const <String>[],
          failedChannels: context.targetChannels,
          skippedChannels: const <String>[],
          cancelled: false,
        ),
      );
      log(LogLevel.error, '前置校验失败: $errSummary');
      return;
    }

    if (context.dryRun) {
      log(LogLevel.info, 'Dry-run 模式：前置校验全部通过，跳过打包与上传。');
      stage(PipelineStage.finished, 'Dry-run 预检完成');
      emit(
        PipelineFinishedEvent(
          timestamp: DateTime.now().toUtc(),
          release: release,
          succeededChannels: context.targetChannels,
          failedChannels: const <String>[],
          skippedChannels: const <String>[],
          cancelled: false,
        ),
      );
      return;
    }

    // -------------------------------------------------------------------------
    // Stage 2: Preparing APK working copy & visual assets
    // -------------------------------------------------------------------------
    stage(PipelineStage.preparingApk, '准备工作副本 APK（对齐 / 签名 / 素材处理）...');
    final artifactsDir = paths.releaseArtifactsDir(
      project.id,
      release.versionCode,
    );
    await Directory(artifactsDir).create(recursive: true);

    final existingWorkCopy = release.apk.workCopyFile.isNotEmpty
        ? paths.resolveReleasePath(
            project.id,
            release.versionCode,
            release.apk.workCopyFile,
          )
        : '';
    final reuseWorkCopy = context.mode == PublishMode.retryFailed &&
        existingWorkCopy.isNotEmpty &&
        await File(existingWorkCopy).exists();

    var workApkPath = reuseWorkCopy
        ? existingWorkCopy
        : p.join(artifactsDir, 'base_work.apk');
    if (!reuseWorkCopy) {
      await File(release.apk.sourcePath).copy(workApkPath);
    }

    final aligned = await toolchain.isZipAligned(workApkPath);
    if (!aligned) {
      log(LogLevel.info, '工作副本未对齐，执行 zipalign...');
      final alignedPath = p.join(artifactsDir, 'base_aligned.apk');
      await toolchain.zipAlign(workApkPath, alignedPath);
      workApkPath = alignedPath;
    }

    final signed = await toolchain.isApkSigned(workApkPath);
    if (!signed) {
      if (!project.signing.isComplete) {
        throw StateError('基础 APK 未签名且项目签名配置不完整，无法继续');
      }
      log(LogLevel.info, '工作副本未签名，执行 apksigner 签名...');
      final signedPath = p.join(artifactsDir, 'base_signed.apk');
      final ksPath =
          paths.resolveProjectPath(project.id, project.signing.keystoreFile);
      await toolchain.signApk(
        inputApkPath: workApkPath,
        outputApkPath: signedPath,
        keystorePath: ksPath,
        signing: project.signing,
      );
      workApkPath = signedPath;
    }

    final relWorkCopy = p.posix.join(
      'artifacts',
      p.basename(workApkPath),
    );
    release = release.copyWith(
      apk: release.apk.copyWith(workCopyFile: relWorkCopy),
    );
    await repository.saveRelease(project.id, release);

    // Compress screenshots (in release screenshots dir) and generate logos if needed.
    final resolvedScreenshots = <String>[];
    for (final relShot in release.notes.screenshots) {
      final absShot =
          paths.resolveReleasePath(project.id, release.versionCode, relShot);
      if (await File(absShot).exists()) {
        await ImageProcessor.compressIfNeeded(File(absShot));
        resolvedScreenshots.add(absShot);
      }
    }

    final resolvedIconPath = paths.resolveReleasePath(
      project.id,
      release.versionCode,
      release.apk.iconFile,
    );
    var logosBySize = <int, String>{};
    if (release.notes.iconChanged &&
        resolvedIconPath.isNotEmpty &&
        await File(resolvedIconPath).exists()) {
      final logosDir = paths.releaseLogosDir(project.id, release.versionCode);
      logosBySize = await ImageProcessor.generateLogoSizes(
        sourceFile: File(resolvedIconPath),
        targetDir: logosDir,
      );
      log(LogLevel.info, '已生成多尺寸应用图标 (${logosBySize.length} 个尺寸)');
    }

    if (cancelToken.isCancelled) {
      stage(PipelineStage.finished, '任务已取消');
      emit(
        PipelineFinishedEvent(
          timestamp: DateTime.now().toUtc(),
          release: release,
          succeededChannels: succeeded,
          failedChannels: failed,
          skippedChannels: skipped,
          cancelled: true,
        ),
      );
      return;
    }

    // -------------------------------------------------------------------------
    // Stage 3: Packaging channel APKs
    // -------------------------------------------------------------------------
    stage(
      PipelineStage.packaging,
      '生成渠道包 (${context.targetChannels.join(", ")})...',
    );

    final channelApkMap = <String, String>{};
    final channelsNeedingBuild = <String>[];
    for (final chId in context.targetChannels) {
      if (context.mode == PublishMode.retryFailed) {
        final existingRel = release.channelResults[chId]?.channelApkFile ?? '';
        if (existingRel.isNotEmpty) {
          final abs = paths.resolveReleasePath(
            project.id,
            release.versionCode,
            existingRel,
          );
          if (await File(abs).exists()) {
            channelApkMap[chId] = abs;
            continue;
          }
        }
      }
      channelsNeedingBuild.add(chId);
    }

    if (channelsNeedingBuild.isNotEmpty) {
      final channelsOutDir =
          paths.releaseChannelsDir(project.id, release.versionCode);
      final built = await toolchain.generateChannelApks(
        inputApkPath: workApkPath,
        channels: channelsNeedingBuild,
        outDir: channelsOutDir,
      );
      channelApkMap.addAll(built);
    }

    for (final chId in context.targetChannels) {
      final builtPath = channelApkMap[chId];
      if (builtPath == null || !await File(builtPath).exists()) {
        throw StateError('渠道包生成失败: $chId');
      }
      final relPath = p.posix.join(
        'artifacts',
        'channels',
        p.basename(builtPath),
      );
      final prev = release.channelResults[chId];
      release = release.withChannelResult(
        (prev ?? ChannelReleaseRecord(channelId: chId)).copyWith(
          channelApkFile: relPath,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    }
    await repository.saveRelease(project.id, release);

    // If packageOnly mode: export all generated channel APKs to outputDir and finish.
    if (context.mode == PublishMode.packageOnly) {
      final outDir = context.outputDir.isNotEmpty
          ? context.outputDir
          : p.join(context.releaseDir, 'exports');
      await Directory(outDir).create(recursive: true);

      for (final chId in context.targetChannels) {
        final srcApk = channelApkMap[chId]!;
        final safeName = project.name
            .replaceAll(RegExp(r'[^\w\u4e00-\u9fa5\-]+'), '_')
            .trim();
        final fileName = context.outputNamingTemplate
            .replaceAll('{name}', safeName.isEmpty ? 'app' : safeName)
            .replaceAll('{package}', project.packageName)
            .replaceAll('{versionName}', release.versionName)
            .replaceAll('{versionCode}', release.versionCode.toString())
            .replaceAll('{channel}', chId);
        final exportedPath = p.join(outDir, fileName);
        await File(srcApk).copy(exportedPath);
        succeeded.add(chId);
        release = release.withChannelResult(
          (release.channelResults[chId] ??
                  ChannelReleaseRecord(channelId: chId))
              .copyWith(
            status: ChannelReleaseStatus.submitted,
            exportedApkPath: exportedPath,
            updatedAt: DateTime.now().toUtc(),
            errorMessage: '',
          ),
        );
        emit(
          ChannelProgressEvent(
            timestamp: DateTime.now().toUtc(),
            channelId: chId,
            phase: ChannelPhase.succeeded,
            message: '已导出渠道包: $exportedPath',
            progress: 1.0,
          ),
        );
      }
      await repository.saveRelease(project.id, release);
      stage(PipelineStage.finished, '渠道包构建并导出完成');
      emit(
        PipelineFinishedEvent(
          timestamp: DateTime.now().toUtc(),
          release: release,
          succeededChannels: succeeded,
          failedChannels: failed,
          skippedChannels: skipped,
          cancelled: false,
        ),
      );
      return;
    }

    // -------------------------------------------------------------------------
    // Stage 4: Concurrent channel publishing
    // -------------------------------------------------------------------------
    stage(
      PipelineStage.publishing,
      context.concurrency <= 1
          ? '开始按队列依次发布...'
          : '开始并发发布 (并发数 ${context.concurrency})...',
    );

    final queue = <String>[];
    for (final chId in context.targetChannels) {
      final plugin = registry.byId(chId)!;
      final snap = onlineStatuses[chId];
      if (plugin.requiresMarketUpload &&
          context.skipAuditing &&
          snap != null &&
          snap.queryState == QueryState.success &&
          snap.auditStatus == AuditStatus.auditing) {
        skipped.add(chId);
        release = release.withChannelResult(
          (release.channelResults[chId] ??
                  ChannelReleaseRecord(channelId: chId))
              .copyWith(
            status: ChannelReleaseStatus.skipped,
            updatedAt: DateTime.now().toUtc(),
            errorMessage: '线上正在审核中，已跳过',
          ),
        );
        emit(
          ChannelProgressEvent(
            timestamp: DateTime.now().toUtc(),
            channelId: chId,
            phase: ChannelPhase.skipped,
            message: '线上正在审核中，已跳过',
          ),
        );
        continue;
      }
      queue.add(chId);
      emit(
        ChannelProgressEvent(
          timestamp: DateTime.now().toUtc(),
          channelId: chId,
          phase: ChannelPhase.queued,
          message: '等待执行',
        ),
      );
    }

    // Serialize release.yaml writes to prevent concurrent write races.
    Future<void> saveChain = Future<void>.value();
    Future<void> persistChannelUpdate(ChannelReleaseRecord record) {
      saveChain = saveChain.then((_) async {
        release = release.withChannelResult(record);
        await repository.saveRelease(project.id, release);
      });
      return saveChain;
    }

    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final chId = queue.removeAt(0);
        final plugin = registry.byId(chId)!;
        final prev = release.channelResults[chId] ??
            ChannelReleaseRecord(channelId: chId);

        if (cancelToken.isCancelled) {
          await persistChannelUpdate(
            prev.copyWith(
              status: ChannelReleaseStatus.cancelled,
              updatedAt: DateTime.now().toUtc(),
              errorMessage: '任务已取消',
            ),
          );
          emit(
            ChannelProgressEvent(
              timestamp: DateTime.now().toUtc(),
              channelId: chId,
              phase: ChannelPhase.cancelled,
              message: '已取消',
            ),
          );
          continue;
        }

        final attempt = prev.attemptCount + 1;
        await persistChannelUpdate(
          prev.copyWith(
            status: ChannelReleaseStatus.running,
            attemptCount: attempt,
            updatedAt: DateTime.now().toUtc(),
            errorMessage: '',
          ),
        );

        final reporter = ChannelProgressReporter(
          channelId: chId,
          emit: emit,
        );
        final execCtx = ChannelExecutionContext(
          publishContext: context.withRelease(release),
          entry: project.channelFor(chId),
          channelApkPath: channelApkMap[chId]!,
          screenshotPaths: resolvedScreenshots,
          iconPath: resolvedIconPath,
          logoPathsBySize: logosBySize,
          tokenStore: tokenStore,
          reporter: reporter,
          cancelToken: cancelToken,
        );

        try {
          final receipt = await plugin.publish(execCtx);
          succeeded.add(chId);
          await persistChannelUpdate(
            (release.channelResults[chId] ?? prev).copyWith(
              status: ChannelReleaseStatus.submitted,
              attemptCount: attempt,
              submittedAt: DateTime.now().toUtc(),
              updatedAt: DateTime.now().toUtc(),
              errorMessage: '',
              remoteReceipt: receipt,
              exportedApkPath:
                  plugin.requiresMarketUpload ? prev.exportedApkPath : receipt,
            ),
          );
          reporter.reportPhase(ChannelPhase.succeeded, '发布成功');
        } catch (err) {
          // Catches both Exception and Error so worker pool never stalls.
          final wrapped = ChannelHttpFactory.wrapError(chId, err);
          if (wrapped.type == ChannelErrorType.cancelled) {
            await persistChannelUpdate(
              (release.channelResults[chId] ?? prev).copyWith(
                status: ChannelReleaseStatus.cancelled,
                attemptCount: attempt,
                updatedAt: DateTime.now().toUtc(),
                errorMessage: wrapped.message,
              ),
            );
            reporter.reportPhase(ChannelPhase.cancelled, wrapped.message);
          } else {
            failed.add(chId);
            await persistChannelUpdate(
              (release.channelResults[chId] ?? prev).copyWith(
                status: ChannelReleaseStatus.failed,
                attemptCount: attempt,
                updatedAt: DateTime.now().toUtc(),
                errorMessage: wrapped.message,
              ),
            );
            reporter.reportPhase(ChannelPhase.failed, wrapped.message);
            reporter.log(LogLevel.error, wrapped.message);
          }
        }
      }
    }

    final workerCount = queue.isEmpty
        ? 0
        : (context.concurrency < queue.length
            ? context.concurrency
            : queue.length);
    await Future.wait<void>(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
    await saveChain;

    stage(PipelineStage.finished, '发布流程结束');
    emit(
      PipelineFinishedEvent(
        timestamp: DateTime.now().toUtc(),
        release: release,
        succeededChannels: succeeded,
        failedChannels: failed,
        skippedChannels: skipped,
        cancelled: cancelToken.isCancelled,
      ),
    );
  }
}
