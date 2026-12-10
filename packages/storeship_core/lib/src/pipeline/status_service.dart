import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../channels/channel_http.dart';
import '../channels/channel_plugin.dart';
import '../channels/channel_registry.dart';
import '../domain/online_status.dart';
import '../domain/project_config.dart';
import '../storage/project_repository.dart';

/// Concurrently queries live app store status for channels of a project.
class StatusService {
  StatusService({
    required this.repository,
    required this.registry,
    ChannelTokenStore? tokenStore,
  }) : tokenStore = tokenStore ?? RepositoryTokenStore(repository);

  final ProjectRepository repository;
  final ChannelRegistry registry;
  final ChannelTokenStore tokenStore;

  /// Queries online status for [channelIds] (defaults to all enabled channels).
  Future<Map<String, OnlineStatusSnapshot>> queryChannels({
    required ProjectConfig project,
    List<String>? channelIds,
    bool forceRefresh = false,
    int? referenceVersionCode,
    int concurrency = 4,
    CancelToken? cancelToken,
    void Function(OnlineStatusSnapshot snapshot)? onChannelUpdated,
  }) async {
    final targets = channelIds ?? project.enabledChannelIds;
    final cached = repository.loadRuntimeCache(project.id);
    final results = <String, OnlineStatusSnapshot>{};
    final queue = List<String>.from(targets);

    Future<void> worker() async {
      while (queue.isNotEmpty) {
        if (cancelToken?.isCancelled == true) return;
        final channelId = queue.removeAt(0);
        final plugin = registry.byId(channelId);
        if (plugin == null) continue;

        final existing = cached.onlineStatuses[channelId];
        if (!forceRefresh && existing != null && existing.isFresh()) {
          results[channelId] = existing;
          onChannelUpdated?.call(existing);
          continue;
        }

        final querying = (existing ?? OnlineStatusSnapshot(channelId: channelId))
            .copyWith(queryState: QueryState.querying, errorMessage: '');
        onChannelUpdated?.call(querying);

        final entry = project.channelFor(channelId);
        final projectDir = repository.paths.projectDir(project.id);
        final credErrors = plugin.validateCredentials(entry, projectDir);
        if (credErrors.isNotEmpty) {
          final failed = OnlineStatusSnapshot(
            channelId: channelId,
            queryState: QueryState.failed,
            errorMessage: credErrors.join('；'),
            queriedAtMs: DateTime.now().millisecondsSinceEpoch,
          );
          results[channelId] = failed;
          await repository.saveOnlineStatus(project.id, failed);
          onChannelUpdated?.call(failed);
          continue;
        }

        try {
          final snap = await plugin.queryOnlineStatus(
            project: project,
            projectDir: projectDir,
            entry: entry,
            tokenStore: tokenStore,
            referenceVersionCode: referenceVersionCode,
            cancelToken: cancelToken,
          );
          results[channelId] = snap;
          await repository.saveOnlineStatus(project.id, snap);
          _appendRawStatusLog(projectDir, snap);
          onChannelUpdated?.call(snap);
        } catch (err) {
          final wrapped = ChannelHttpFactory.wrapError(channelId, err);
          final failed = OnlineStatusSnapshot(
            channelId: channelId,
            queryState: QueryState.failed,
            errorMessage: wrapped.message,
            queriedAtMs: DateTime.now().millisecondsSinceEpoch,
          );
          results[channelId] = failed;
          await repository.saveOnlineStatus(project.id, failed);
          _appendRawStatusLog(projectDir, failed);
          onChannelUpdated?.call(failed);
        }
      }
    }

    final workerCount =
        targets.isEmpty ? 0 : (concurrency < targets.length ? concurrency : targets.length);
    await Future.wait<void>(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
    return results;
  }

  void _appendRawStatusLog(String projectDir, OnlineStatusSnapshot snap) {
    try {
      final file = File(p.join(projectDir, 'status_raw.jsonl'));
      file.parent.createSync(recursive: true);
      final record = <String, dynamic>{
        'timestamp': DateTime.now().toIso8601String(),
        'channelId': snap.channelId,
        'snapshot': snap.toJson(),
        if (snap.rawResponse != null) 'rawResponse': snap.rawResponse,
      };
      file.writeAsStringSync(
        '${jsonEncode(record)}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // non-fatal diagnostic logging
    }
  }
}
