import 'project_config.dart';
import 'release_record.dart';

enum PublishMode {
  /// Only align, sign, and generate channel APKs into output directory.
  packageOnly,

  /// Full pipeline: align, sign, package, upload & submit to target channels.
  publish,

  /// Retry failed channels from an existing release (reuses generated APKs when present).
  retryFailed,
}

enum PipelineStage {
  validating,
  preparingApk,
  packaging,
  publishing,
  finished,
}

enum ChannelPhase {
  queued,
  uploadingApk,
  uploadingAssets,
  submitting,
  polling,
  succeeded,
  failed,
  skipped,
  cancelled,
}

enum LogLevel {
  debug,
  info,
  warning,
  error,
}

enum ChannelErrorType {
  invalidConfig,
  authFailed,
  apiRejected,
  networkError,
  pollTimeout,
  cancelled,
  unknown,
}

/// Normalized exception thrown by any [ChannelPlugin].
class ChannelException implements Exception {
  const ChannelException({
    required this.channelId,
    required this.type,
    required this.message,
    this.rawCode,
    this.cause,
  });

  final String channelId;
  final ChannelErrorType type;
  final String message;
  final String? rawCode;
  final Object? cause;

  @override
  String toString() {
    final codePart = rawCode != null ? ' [code=$rawCode]' : '';
    return 'ChannelException($channelId, ${type.name}$codePart): $message';
  }
}

/// Structured events emitted by [PublishPipeline] for both Desktop UI and CLI.
sealed class PipelineEvent {
  const PipelineEvent({required this.timestamp});

  final DateTime timestamp;

  Map<String, dynamic> toJson();
}

final class StageChangedEvent extends PipelineEvent {
  const StageChangedEvent({
    required super.timestamp,
    required this.stage,
    required this.message,
  });

  final PipelineStage stage;
  final String message;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'event': 'stage',
        'timestamp': timestamp.toUtc().toIso8601String(),
        'stage': stage.name,
        'message': message,
      };
}

final class ChannelProgressEvent extends PipelineEvent {
  const ChannelProgressEvent({
    required super.timestamp,
    required this.channelId,
    required this.phase,
    required this.message,
    this.progress,
    this.sentBytes,
    this.totalBytes,
  });

  final String channelId;
  final ChannelPhase phase;
  final String message;

  /// Normalized progress in `[0.0, 1.0]`, if applicable.
  final double? progress;
  final int? sentBytes;
  final int? totalBytes;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'event': 'channel_progress',
        'timestamp': timestamp.toUtc().toIso8601String(),
        'channelId': channelId,
        'phase': phase.name,
        'message': message,
        if (progress != null) 'progress': progress,
        if (sentBytes != null) 'sentBytes': sentBytes,
        if (totalBytes != null) 'totalBytes': totalBytes,
      };
}

final class PipelineLogEvent extends PipelineEvent {
  const PipelineLogEvent({
    required super.timestamp,
    required this.level,
    required this.message,
    this.channelId,
  });

  final LogLevel level;
  final String message;
  final String? channelId;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'event': 'log',
        'timestamp': timestamp.toUtc().toIso8601String(),
        'level': level.name,
        if (channelId != null) 'channelId': channelId,
        'message': message,
      };
}

final class PipelineFinishedEvent extends PipelineEvent {
  const PipelineFinishedEvent({
    required super.timestamp,
    required this.release,
    required this.succeededChannels,
    required this.failedChannels,
    required this.skippedChannels,
    required this.cancelled,
  });

  final ReleaseRecord release;
  final List<String> succeededChannels;
  final List<String> failedChannels;
  final List<String> skippedChannels;
  final bool cancelled;

  bool get isAllSuccess => !cancelled && failedChannels.isEmpty;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'event': 'finished',
        'timestamp': timestamp.toUtc().toIso8601String(),
        'versionCode': release.versionCode,
        'versionName': release.versionName,
        'succeeded': succeededChannels,
        'failed': failedChannels,
        'skipped': skippedChannels,
        'cancelled': cancelled,
      };
}

/// Immutable snapshot frozen at the start of a publish/package run.
class PublishContext {
  const PublishContext({
    required this.project,
    required this.projectDir,
    required this.release,
    required this.releaseDir,
    required this.mode,
    required this.targetChannels,
    required this.concurrency,
    required this.outputDir,
    required this.outputNamingTemplate,
    this.skipAuditing = true,
    this.forceOlderVersion = false,
    this.dryRun = false,
    this.logoDir = '',
  });

  final ProjectConfig project;
  final String projectDir;
  final ReleaseRecord release;
  final String releaseDir;
  final PublishMode mode;
  final List<String> targetChannels;
  final int concurrency;
  final String outputDir;
  final String outputNamingTemplate;
  final bool skipAuditing;
  final bool forceOlderVersion;
  final bool dryRun;
  final String logoDir;

  PublishContext withRelease(ReleaseRecord nextRelease) => PublishContext(
        project: project,
        projectDir: projectDir,
        release: nextRelease,
        releaseDir: releaseDir,
        mode: mode,
        targetChannels: targetChannels,
        concurrency: concurrency,
        outputDir: outputDir,
        outputNamingTemplate: outputNamingTemplate,
        skipAuditing: skipAuditing,
        forceOlderVersion: forceOlderVersion,
        dryRun: dryRun,
        logoDir: logoDir,
      );
}
