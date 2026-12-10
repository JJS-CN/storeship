import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../domain/online_status.dart';
import '../domain/pipeline_event.dart';
import '../domain/project_config.dart';
import '../storage/project_repository.dart';

enum ChannelFieldType {
  text,
  secret,
  file,
}

/// Declarative schema for a single channel credential field.
/// Desktop UI renders forms directly from this schema without reflecting `toJson()`.
class ChannelFieldSchema {
  const ChannelFieldSchema({
    required this.key,
    required this.label,
    this.type = ChannelFieldType.text,
    this.required = true,
    this.hint = '',
    this.allowedExtensions = const <String>[],
  });

  final String key;
  final String label;
  final ChannelFieldType type;
  final bool required;
  final String hint;
  final List<String> allowedExtensions;
}

/// Persists and retrieves OAuth access tokens outside `project.yaml`.
abstract class ChannelTokenStore {
  ChannelTokenCache? read(String projectId, String channelId);
  Future<void> write(
    String projectId,
    String channelId,
    ChannelTokenCache token,
  );
}

class RepositoryTokenStore implements ChannelTokenStore {
  RepositoryTokenStore(this._repository);

  final ProjectRepository _repository;

  @override
  ChannelTokenCache? read(String projectId, String channelId) {
    return _repository.loadRuntimeCache(projectId).tokens[channelId];
  }

  @override
  Future<void> write(
    String projectId,
    String channelId,
    ChannelTokenCache token,
  ) {
    return _repository.saveChannelToken(projectId, channelId, token);
  }
}

/// Throttled, bounds-clamped progress reporter for a single channel execution.
class ChannelProgressReporter {
  ChannelProgressReporter({
    required this.channelId,
    required void Function(PipelineEvent event) emit,
    this.throttle = const Duration(milliseconds: 100),
  }) : _emit = emit;

  final String channelId;
  final void Function(PipelineEvent event) _emit;
  final Duration throttle;

  DateTime _lastProgressEmit = DateTime.fromMillisecondsSinceEpoch(0);

  void reportPhase(ChannelPhase phase, String message) {
    _emit(
      ChannelProgressEvent(
        timestamp: DateTime.now().toUtc(),
        channelId: channelId,
        phase: phase,
        message: message,
      ),
    );
  }

  void reportUpload(
    ChannelPhase phase, {
    required int sent,
    required int total,
    String label = '上传中',
  }) {
    final safeTotal = total > 0 ? total : (sent > 0 ? sent : 1);
    final safeSent = sent.clamp(0, safeTotal);
    final ratio = (safeSent / safeTotal).clamp(0.0, 1.0);
    final now = DateTime.now().toUtc();
    final isTerminal = safeSent >= safeTotal;
    if (!isTerminal && now.difference(_lastProgressEmit) < throttle) {
      return;
    }
    _lastProgressEmit = now;
    final pct = (ratio * 100).round();
    _emit(
      ChannelProgressEvent(
        timestamp: now,
        channelId: channelId,
        phase: phase,
        message: '$label $pct% (${_formatBytes(safeSent)} / ${_formatBytes(safeTotal)})',
        progress: ratio,
        sentBytes: safeSent,
        totalBytes: safeTotal,
      ),
    );
  }

  void log(LogLevel level, String message) {
    _emit(
      PipelineLogEvent(
        timestamp: DateTime.now().toUtc(),
        level: level,
        channelId: channelId,
        message: message,
      ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Everything a [ChannelPlugin] needs to publish a release without touching globals.
class ChannelExecutionContext {
  const ChannelExecutionContext({
    required this.publishContext,
    required this.entry,
    required this.channelApkPath,
    required this.screenshotPaths,
    required this.iconPath,
    required this.logoPathsBySize,
    required this.tokenStore,
    required this.reporter,
    required this.cancelToken,
  });

  final PublishContext publishContext;
  final ChannelEntry entry;
  final String channelApkPath;
  final List<String> screenshotPaths;
  final String iconPath;
  final Map<int, String> logoPathsBySize;
  final ChannelTokenStore tokenStore;
  final ChannelProgressReporter reporter;
  final CancelToken cancelToken;

  ProjectConfig get project => publishContext.project;
  String get projectDir => publishContext.projectDir;

  /// Resolves a file credential (such as `publicCerFile`) against [projectDir].
  String resolveCredentialFile(String key) {
    final stored = entry.value(key);
    if (stored.isEmpty) return '';
    if (p.isAbsolute(stored)) return stored;
    return p.normalize(p.join(projectDir, stored));
  }
}

/// Contract implemented by every app market channel (and the official channel).
abstract class ChannelPlugin {
  const ChannelPlugin();

  String get id;
  String get displayName;
  String get docsUrl;

  /// False for channels like `official` that only export a local channel APK.
  bool get requiresMarketUpload => true;

  List<ChannelFieldSchema> get fieldSchemas;

  /// Validates required credentials and file existence without throwing.
  List<String> validateCredentials(ChannelEntry entry, String projectDir) {
    final errors = <String>[];
    for (final schema in fieldSchemas) {
      if (!schema.required) continue;
      final val = entry.value(schema.key).trim();
      if (val.isEmpty) {
        errors.add('缺少必填项「${schema.label}」');
        continue;
      }
      if (schema.type == ChannelFieldType.file) {
        final resolved =
            p.isAbsolute(val) ? val : p.normalize(p.join(projectDir, val));
        if (!File(resolved).existsSync()) {
          errors.add('文件「${schema.label}」不存在: $val');
        }
      }
    }
    return errors;
  }

  /// Queries live store status (on-shelf version + current audit state).
  Future<OnlineStatusSnapshot> queryOnlineStatus({
    required ProjectConfig project,
    required String projectDir,
    required ChannelEntry entry,
    required ChannelTokenStore tokenStore,
    int? referenceVersionCode,
    CancelToken? cancelToken,
  });

  /// Publishes (or exports, for `official`) the release for this channel.
  /// Returns an optional receipt or exported file path.
  Future<String> publish(ChannelExecutionContext ctx);
}
