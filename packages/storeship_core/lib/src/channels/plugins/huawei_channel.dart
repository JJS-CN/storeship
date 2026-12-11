import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../domain/online_status.dart';
import '../../domain/pipeline_event.dart';
import '../../domain/project_config.dart';
import '../../domain/release_record.dart';
import '../channel_http.dart';
import '../channel_plugin.dart';

class HuaweiChannelPlugin extends ChannelPlugin {
  const HuaweiChannelPlugin();

  static const String _baseUrl = 'https://connect-api.cloud.huawei.com/api';

  @override
  String get id => 'huawei';

  @override
  String get displayName => '华为应用市场';

  @override
  String get docsUrl =>
      'https://developer.huawei.com/consumer/cn/doc/AppGallery-connect-References/agcapi-app-info-query-0000001158365045';

  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[
        ChannelFieldSchema(key: 'appId', label: 'App ID'),
        ChannelFieldSchema(key: 'clientId', label: 'Client ID'),
        ChannelFieldSchema(
          key: 'clientSecret',
          label: 'Client Secret',
          type: ChannelFieldType.secret,
        ),
      ];

  Future<String> _ensureToken(
    Dio dio, {
    required String projectId,
    required ChannelEntry entry,
    required ChannelTokenStore tokenStore,
    CancelToken? cancelToken,
  }) async {
    final cached = tokenStore.read(projectId, id);
    if (cached != null && cached.isValid()) {
      return cached.accessToken;
    }

    final response = await dio.post<dynamic>(
      '$_baseUrl/oauth2/v1/token',
      data: <String, dynamic>{
        'grant_type': 'client_credentials',
        'client_id': entry.value('clientId'),
        'client_secret': entry.value('clientSecret'),
      },
      cancelToken: cancelToken,
    );
    final data = response.data;
    if (data is! Map || data['access_token'] == null) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.authFailed,
        message: '获取华为 AccessToken 失败',
      );
    }
    final accessToken = data['access_token'].toString();
    final expiresIn = (data['expires_in'] as num?)?.toInt() ?? 3600;
    final expireAtMs =
        DateTime.now().add(Duration(seconds: expiresIn)).millisecondsSinceEpoch;
    await tokenStore.write(
      projectId,
      id,
      ChannelTokenCache(accessToken: accessToken, expireAtMs: expireAtMs),
    );
    return accessToken;
  }

  Map<String, dynamic> _authHeaders(String token, ChannelEntry entry) =>
      <String, dynamic>{
        'Authorization': 'Bearer $token',
        'client_id': entry.value('clientId'),
      };

  Map<String, dynamic> _unwrap(Response<dynamic> response) {
    final data = response.data;
    if (data is! Map) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        message: '华为接口返回格式异常',
      );
    }
    final map = Map<String, dynamic>.from(data);
    final ret = map['ret'];
    if (ret is Map && ret['code'] != null && ret['code'] != 0) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        rawCode: ret['code'].toString(),
        message: ret['msg']?.toString() ?? map['message']?.toString() ?? '华为接口错误',
      );
    }
    return map;
  }

  @override
  Future<OnlineStatusSnapshot> queryOnlineStatus({
    required ProjectConfig project,
    required String projectDir,
    required ChannelEntry entry,
    required ChannelTokenStore tokenStore,
    int? referenceVersionCode,
    CancelToken? cancelToken,
  }) async {
    final dio = ChannelHttpFactory.create();
    try {
      final token = await _ensureToken(
        dio,
        projectId: project.id,
        entry: entry,
        tokenStore: tokenStore,
        cancelToken: cancelToken,
      );
      final resp = await dio.get<dynamic>(
        '$_baseUrl/publish/v2/app-info',
        queryParameters: <String, dynamic>{'appId': entry.value('appId')},
        options: Options(headers: _authHeaders(token, entry)),
        cancelToken: cancelToken,
      );
      final data = _unwrap(resp);
      final appInfo = Map<String, dynamic>.from(data['appInfo'] as Map? ?? {});
      final auditInfo =
          Map<String, dynamic>.from(data['auditInfo'] as Map? ?? {});

      final releaseState = (appInfo['releaseState'] as num?)?.toInt() ?? -1;
      final auditStatus = switch (releaseState) {
        4 || 5 => AuditStatus.auditing,
        0 => AuditStatus.approved,
        8 => AuditStatus.rejected,
        2 || 3 || 7 => AuditStatus.offShelf,
        _ => AuditStatus.unknown,
      };

      return OnlineStatusSnapshot(
        channelId: id,
        queryState: QueryState.success,
        auditStatus: auditStatus,
        versionCode: (appInfo['versionCode'] as num?)?.toInt() ?? 0,
        versionName: appInfo['versionNumber']?.toString() ?? '',
        onShelfVersionCode:
            (appInfo['onShelfVersionCode'] as num?)?.toInt() ?? 0,
        onShelfVersionName: appInfo['onShelfVersionNumber']?.toString() ?? '',
        updateTime: appInfo['updateTime']?.toString() ?? '',
        message: auditInfo['auditOpinion']?.toString() ?? '',
        queriedAtMs: DateTime.now().millisecondsSinceEpoch,
        rawResponse: data,
      );
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    final dio = ChannelHttpFactory.create();
    final appId = ctx.entry.value('appId');
    final uploadStartMs = DateTime.now().millisecondsSinceEpoch;
    try {
      final token = await _ensureToken(
        dio,
        projectId: ctx.project.id,
        entry: ctx.entry,
        tokenStore: ctx.tokenStore,
        cancelToken: ctx.cancelToken,
      );
      final headers = _authHeaders(token, ctx.entry);

      final infoResp = await dio.get<dynamic>(
        '$_baseUrl/publish/v2/app-info',
        queryParameters: <String, dynamic>{'appId': appId},
        options: Options(headers: headers),
        cancelToken: ctx.cancelToken,
      );
      final infoData = _unwrap(infoResp);
      final languages = (infoData['languages'] as List?) ?? const <dynamic>[];

      for (final rawLang in languages) {
        if (rawLang is! Map) continue;
        final lang = rawLang['lang']?.toString() ?? '';
        if (lang != 'zh-CN') continue;

        final langBody = <String, dynamic>{
          'lang': lang,
          'appName': rawLang['appName'],
          'appDesc': rawLang['appDesc'],
          'briefInfo': rawLang['briefInfo'],
          'newFeatures': ctx.publishContext.release.notes.updateDesc,
        };

        await _uploadFiles(
          dio,
          headers: headers,
          appId: appId,
          lang: lang,
          filePaths: <String>[ctx.channelApkPath],
          fileType: 5, // apk
          phase: ChannelPhase.uploadingApk,
          label: '上传 APK',
          ctx: ctx,
        );

        if (ctx.publishContext.release.notes.iconChanged) {
          final icon216 = ctx.logoPathsBySize[216] ?? ctx.iconPath;
          if (icon216.isNotEmpty && await File(icon216).exists()) {
            await _uploadFiles(
              dio,
              headers: headers,
              appId: appId,
              lang: lang,
              filePaths: <String>[icon216],
              fileType: 0, // icon
              phase: ChannelPhase.uploadingAssets,
              label: '上传图标',
              ctx: ctx,
            );
          }
        }

        if (ctx.screenshotPaths.isNotEmpty) {
          await _uploadFiles(
            dio,
            headers: headers,
            appId: appId,
            lang: lang,
            filePaths: ctx.screenshotPaths,
            fileType: 2, // screenshot
            phase: ChannelPhase.uploadingAssets,
            label: '上传截图',
            ctx: ctx,
          );
        }

        ctx.reporter.reportPhase(ChannelPhase.submitting, '更新华为版本文案');
        _unwrap(
          await dio.put<dynamic>(
            '$_baseUrl/publish/v2/app-language-info',
            queryParameters: <String, dynamic>{'appId': appId},
            data: langBody,
            options: Options(headers: headers),
            cancelToken: ctx.cancelToken,
          ),
        );
      }

      await _pollPackageStatus(
        dio,
        headers: headers,
        appId: appId,
        uploadStartMs: uploadStartMs,
        ctx: ctx,
      );

      ctx.reporter.reportPhase(ChannelPhase.submitting, '提交华为审核');
      final releaseType =
          ctx.publishContext.release.releaseType == ReleaseType.scheduled
              ? 3
              : 1;
      _unwrap(
        await dio.post<dynamic>(
          '$_baseUrl/publish/v2/app-submit',
          queryParameters: <String, dynamic>{
            'appId': appId,
            'releaseType': releaseType,
          },
          options: Options(headers: headers),
          cancelToken: ctx.cancelToken,
        ),
      );
      return 'submitted';
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }

  Future<void> _uploadFiles(
    Dio dio, {
    required Map<String, dynamic> headers,
    required String appId,
    required String lang,
    required List<String> filePaths,
    required int fileType,
    required ChannelPhase phase,
    required String label,
    required ChannelExecutionContext ctx,
  }) async {
    final filesPayload = <Map<String, dynamic>>[];
    for (final filePath in filePaths) {
      final file = File(filePath);
      final fileName = p.basename(filePath);
      final length = await file.length();

      final optResp = _unwrap(
        await dio.get<dynamic>(
          '$_baseUrl/publish/v2/upload-url/for-obs',
          queryParameters: <String, dynamic>{
            'appId': appId,
            'fileName': fileName,
            'contentLength': length,
          },
          options: Options(headers: headers),
          cancelToken: ctx.cancelToken,
        ),
      );
      final urlInfo = Map<String, dynamic>.from(optResp['urlInfo'] as Map);
      final objectId = urlInfo['objectId'];
      final url = urlInfo['url'].toString();
      final optHeaders =
          Map<String, dynamic>.from(urlInfo['headers'] as Map? ?? {});
      optHeaders['Content-Length'] = length;

      final uploadDio = ChannelHttpFactory.create(
        contentType: 'application/octet-stream',
      );
      await uploadDio.put<dynamic>(
        url,
        data: file.openRead(),
        options: Options(headers: optHeaders),
        cancelToken: ctx.cancelToken,
        onSendProgress: (sent, total) => ctx.reporter.reportUpload(
          phase,
          sent: sent,
          total: total > 0 ? total : length,
          label: label,
        ),
      );
      filesPayload.add(<String, dynamic>{
        'fileName': fileName,
        'fileDestUrl': objectId,
      });
    }

    _unwrap(
      await dio.put<dynamic>(
        '$_baseUrl/publish/v2/app-file-info',
        queryParameters: <String, dynamic>{'appId': appId},
        data: <String, dynamic>{
          'lang': lang,
          'fileType': fileType,
          'files': filesPayload,
        },
        options: Options(headers: headers),
        cancelToken: ctx.cancelToken,
      ),
    );
  }

  Future<void> _pollPackageStatus(
    Dio dio, {
    required Map<String, dynamic> headers,
    required String appId,
    required int uploadStartMs,
    required ChannelExecutionContext ctx,
  }) async {
    const maxAttempts = 36; // 36 * 5s = 3 minutes
    var effectivePkgId = '';

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (ctx.cancelToken.isCancelled) {
        throw ChannelException(
          channelId: id,
          type: ChannelErrorType.cancelled,
          message: '轮询已取消',
        );
      }
      ctx.reporter.reportPhase(
        ChannelPhase.polling,
        '等待华为解析包体 ($attempt/$maxAttempts)',
      );
      await Future<void>.delayed(const Duration(seconds: 5));
      if (ctx.cancelToken.isCancelled) {
        throw ChannelException(
          channelId: id,
          type: ChannelErrorType.cancelled,
          message: '轮询已取消',
        );
      }

      if (effectivePkgId.isEmpty) {
        final pkgListRes = _unwrap(
          await dio.get<dynamic>(
            '$_baseUrl/publish/v2/package-list',
            queryParameters: <String, dynamic>{'appId': appId},
            options: Options(headers: headers),
            cancelToken: ctx.cancelToken,
          ),
        );
        final list = pkgListRes['pkgList'] as List? ?? const <dynamic>[];
        if (list.isEmpty) continue;
        final pkg = Map<String, dynamic>.from(list.first as Map);
        final uploadTime = (pkg['uploadTime'] as num?)?.toInt() ?? 0;
        if (uploadTime <= uploadStartMs) continue;
        effectivePkgId = pkg['pkgVersion']?.toString() ?? '';
        if (effectivePkgId.isEmpty) continue;
      }

      final stateRes = _unwrap(
        await dio.get<dynamic>(
          '$_baseUrl/publish/v2/package/compile/status',
          queryParameters: <String, dynamic>{
            'appId': appId,
            'pkgIds': effectivePkgId,
          },
          options: Options(headers: headers),
          cancelToken: ctx.cancelToken,
        ),
      );
      final stateList = stateRes['pkgStateList'] as List? ?? const <dynamic>[];
      if (stateList.isEmpty) continue;
      final successStatus =
          (stateList.first['successStatus'] as num?)?.toInt() ?? -1;
      if (successStatus == 0) {
        return;
      } else if (successStatus == 1) {
        continue;
      } else {
        throw ChannelException(
          channelId: id,
          type: ChannelErrorType.apiRejected,
          rawCode: successStatus.toString(),
          message: '华为包体解析失败 (successStatus=$successStatus)',
        );
      }
    }

    throw ChannelException(
      channelId: id,
      type: ChannelErrorType.pollTimeout,
      message: '等待华为解析包体超时（已轮询 $maxAttempts 次）',
    );
  }
}
