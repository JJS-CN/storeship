import 'dart:async';

import 'package:dio/dio.dart';

import 'redaction.dart';

enum JobState {
  queued,
  running,
  succeeded,
  failed,
  cancelled,
}

/// Mutable in-memory publish/package job tracked by the MCP server.
class PublishJob {
  PublishJob({
    required this.id,
    required this.projectId,
    required this.mode,
    required this.dryRun,
    required this.redactor,
    this.onProgress,
    required this.ownedLocks,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now().toUtc();

  final String id;
  final String projectId;
  final String mode;
  final bool dryRun;
  final Redactor redactor;
  final void Function(String message, int progress)? onProgress;
  final Set<String> ownedLocks;
  final DateTime createdAt;

  final CancelToken cancelToken = CancelToken();
  final List<Map<String, dynamic>> _logs = <Map<String, dynamic>>[];
  final Map<String, Map<String, dynamic>> _channels =
      <String, Map<String, dynamic>>{};
  final Completer<void> _done = Completer<void>();

  JobState state = JobState.queued;
  String stage = 'queued';
  String message = '任务已创建，等待执行';
  String? versionName;
  int? versionCode;
  DateTime? startedAt;
  DateTime? finishedAt;
  bool cancelRequested = false;
  String? errorCode;
  String? errorMessage;
  Map<String, dynamic>? result;

  int _progressSeq = 0;
  static const int _maxLogs = 200;

  Future<void> get done => _done.future;

  bool get isTerminal =>
      state == JobState.succeeded ||
      state == JobState.failed ||
      state == JobState.cancelled;

  void markRunning() {
    if (isTerminal) return;
    state = JobState.running;
    startedAt = DateTime.now().toUtc();
  }

  void setVersion(int code, String name) {
    versionCode = code;
    versionName = name;
  }

  void updateStage(String nextStage, String nextMessage) {
    if (isTerminal) return;
    stage = nextStage;
    message = redactor.redactText(nextMessage);
    _emitProgress(message);
  }

  void updateChannel(
    String channelId, {
    required String phase,
    required String message,
    double? progress,
    int? sentBytes,
    int? totalBytes,
  }) {
    if (isTerminal) return;
    final cleanMessage = redactor.redactText(message);
    final entry = _channels.putIfAbsent(
      channelId,
      () => <String, dynamic>{'channelId': channelId},
    );
    entry['phase'] = phase;
    entry['message'] = cleanMessage;
    if (progress != null) entry['progress'] = progress.clamp(0.0, 1.0);
    if (sentBytes != null) entry['sentBytes'] = sentBytes;
    if (totalBytes != null) entry['totalBytes'] = totalBytes;
    entry['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    _emitProgress(cleanMessage);
  }

  void addLog(String level, String message, {String? channelId}) {
    final clean = redactor.redactText(message);
    _logs.add(<String, dynamic>{
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'level': level,
      if (channelId != null) 'channelId': channelId,
      'message': clean,
    });
    if (_logs.length > _maxLogs) {
      _logs.removeRange(0, _logs.length - _maxLogs);
    }
  }

  void requestCancel() {
    if (isTerminal) return;
    if (!cancelRequested) {
      cancelRequested = true;
      message = '已请求取消任务';
      stage = 'cancelling';
      cancelToken.cancel('cancelled by job_cancel');
      _emitProgress(message);
    }
  }

  void complete({
    required JobState finalState,
    required String finalStage,
    required String finalMessage,
    Map<String, dynamic>? finalResult,
    String? code,
    String? error,
  }) {
    if (isTerminal) return;
    state = finalState;
    stage = finalStage;
    message = redactor.redactText(finalMessage);
    finishedAt = DateTime.now().toUtc();
    result = finalResult == null ? null : redactor.sanitizeMap(finalResult);
    errorCode = code;
    errorMessage = error == null ? null : redactor.redactText(error);
    _emitProgress(message);
    if (!_done.isCompleted) _done.complete();
  }

  void fail(String code, String error) {
    complete(
      finalState: JobState.failed,
      finalStage: 'failed',
      finalMessage: error,
      code: code,
      error: error,
    );
  }

  void _emitProgress(String rawMessage) {
    final callback = onProgress;
    if (callback == null) return;
    _progressSeq += 1;
    callback(redactor.redactText(rawMessage), _progressSeq);
  }

  Map<String, dynamic> snapshot() {
    final channels = <String, dynamic>{};
    for (final entry in _channels.entries) {
      channels[entry.key] = Map<String, dynamic>.from(entry.value);
    }
    return <String, dynamic>{
      'jobId': id,
      'projectId': projectId,
      'mode': mode,
      'dryRun': dryRun,
      'versionCode': versionCode,
      'versionName': versionName,
      'state': state.name,
      'stage': stage,
      'message': message,
      'cancelRequested': cancelRequested,
      'createdAt': createdAt.toIso8601String(),
      'startedAt': startedAt?.toIso8601String(),
      'finishedAt': finishedAt?.toIso8601String(),
      'channels': channels,
      'logs': List<Map<String, dynamic>>.from(_logs),
      'result': result,
      if (errorCode != null || errorMessage != null)
        'error': <String, dynamic>{
          'code': errorCode ?? 'publish_error',
          'message': errorMessage ?? '发布任务失败',
        },
    };
  }
}

/// In-memory job registry plus active lock table used to prevent duplicate
/// concurrent submissions for the same project/APK/version.
class JobManager {
  final Map<String, PublishJob> _jobs = <String, PublishJob>{};
  final Set<String> _activeLocks = <String>{};
  int _counter = 0;

  PublishJob? byId(String id) => _jobs[id];

  bool isLocked(String key) => _activeLocks.contains(key);

  bool tryLock(String key) {
    if (_activeLocks.contains(key)) return false;
    _activeLocks.add(key);
    return true;
  }

  void unlock(String key) {
    _activeLocks.remove(key);
  }

  void unlockAll(Iterable<String> keys) {
    for (final key in keys) {
      _activeLocks.remove(key);
    }
  }

  PublishJob create({
    required String projectId,
    required String mode,
    required bool dryRun,
    required Redactor redactor,
    required Set<String> ownedLocks,
    void Function(String message, int progress)? onProgress,
  }) {
    _counter += 1;
    final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final id = 'job_${stamp}_$_counter';
    final job = PublishJob(
      id: id,
      projectId: projectId,
      mode: mode,
      dryRun: dryRun,
      redactor: redactor,
      onProgress: onProgress,
      ownedLocks: ownedLocks,
    );
    _jobs[id] = job;
    return job;
  }
}
