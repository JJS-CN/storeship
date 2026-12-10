import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../domain/online_status.dart';
import '../../domain/pipeline_event.dart';
import '../../domain/project_config.dart';
import '../channel_plugin.dart';

/// Official channel plugin: exports the `official` channel APK to the output
/// directory using the configured naming template without uploading to a store.
class OfficialChannelPlugin extends ChannelPlugin {
  const OfficialChannelPlugin();

  @override
  String get id => 'official';

  @override
  String get displayName => '官网包';

  @override
  String get docsUrl => '';

  @override
  bool get requiresMarketUpload => false;

  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[];

  @override
  Future<OnlineStatusSnapshot> queryOnlineStatus({
    required ProjectConfig project,
    required String projectDir,
    required ChannelEntry entry,
    required ChannelTokenStore tokenStore,
    int? referenceVersionCode,
    CancelToken? cancelToken,
  }) async {
    return OnlineStatusSnapshot(
      channelId: id,
      queryState: QueryState.success,
      auditStatus: AuditStatus.approved,
      message: '仅本地导出渠道包，无需查询线上状态',
      queriedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    final publishCtx = ctx.publishContext;
    final outDir = publishCtx.outputDir.isNotEmpty
        ? publishCtx.outputDir
        : p.join(publishCtx.releaseDir, 'exports');
    await Directory(outDir).create(recursive: true);

    final safeName = publishCtx.project.name
        .replaceAll(RegExp(r'[^\w\u4e00-\u9fa5\-]+'), '_')
        .trim();
    final fileName = publishCtx.outputNamingTemplate
        .replaceAll('{name}', safeName.isEmpty ? 'app' : safeName)
        .replaceAll('{package}', publishCtx.project.packageName)
        .replaceAll('{versionName}', publishCtx.release.versionName)
        .replaceAll('{versionCode}', publishCtx.release.versionCode.toString())
        .replaceAll('{channel}', id);

    final targetPath = p.join(outDir, fileName);
    ctx.reporter.reportPhase(ChannelPhase.submitting, '正在导出官网包到 $targetPath');
    await File(ctx.channelApkPath).copy(targetPath);
    ctx.reporter.reportPhase(ChannelPhase.succeeded, '官网包已导出: $targetPath');
    return targetPath;
  }
}
