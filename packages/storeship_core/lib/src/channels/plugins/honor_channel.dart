import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../domain/online_status.dart';
import '../../domain/pipeline_event.dart';
import '../../domain/project_config.dart';
import '../../domain/release_record.dart';
import '../channel_http.dart';
import '../channel_plugin.dart';

class HonorChannelPlugin extends ChannelPlugin {
  const HonorChannelPlugin();

  static const String _baseUrl =
      'https://appmarket-openapi-drcn.cloud.honor.com/openapi';

  @override
  String get id => 'honor';

  @override
  String get displayName => '荣耀应用市场';

  @override
  String get docsUrl => 'https://developer.honor.com/cn/doc/guides/101359';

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

    final tokenDio = ChannelHttpFactory.create(
      contentType: Headers.formUrlEncodedContentType,
    );
    final resp = await tokenDio.post<dynamic>(
      'https://iam.developer.honor.com/auth/token',
      data: <String, dynamic>{
        'grant_type': 'client_credentials',
        'client_id': entry.value('clientId'),
        'client_secret': entry.value('clientSecret'),
      },
      cancelToken: cancelToken,
    );
    final data = resp.data;
    if (data is! Map || data['access_token'] == null) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.authFailed,
        message: '获取荣耀 AccessToken 失败',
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

  dynamic _unwrap(Response<dynamic> response) {
    final data = response.data;
    if (data is! Map) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        message: '荣耀接口返回格式异常',
      );
    }
    final code = (data['code'] as num?)?.toInt();
    if (code != 0) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        rawCode: code?.toString(),
        message: data['message']?.toString() ?? '荣耀接口错误',
      );
    }
    return data['data'];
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
    final dio = ChannelHttpFactory.create(contentType: Headers.jsonContentType);
    final appId = entry.value('appId');
    try {
      final token = await _ensureToken(
        dio,
        projectId: project.id,
        entry: entry,
        tokenStore: tokenStore,
        cancelToken: cancelToken,
      );
      final headers = _authHeaders(token, entry);

      final detail = Map<String, dynamic>.from(
        _unwrap(
          await dio.get<dynamic>(
            '$_baseUrl/v1/publish/get-app-detail',
            queryParameters: <String, dynamic>{'appId': appId},
            options: Options(headers: headers),
            cancelToken: cancelToken,
          ),
        ) as Map,
      );
      final releaseInfo =
          Map<String, dynamic>.from(detail['releaseInfo'] as Map? ?? {});
      final publishInfo =
          Map<String, dynamic>.from(detail['publishInfo'] as Map? ?? {});

      final audit = Map<String, dynamic>.from(
        _unwrap(
          await dio.get<dynamic>(
            '$_baseUrl/v1/publish/get-app-current-release',
            queryParameters: <String, dynamic>{'appId': appId},
            options: Options(headers: headers),
            cancelToken: cancelToken,
          ),
        ) as Map,
      );

      final releaseState = (releaseInfo['releaseState'] as num?)?.toInt() ?? -1;
      final state = (audit['auditResult'] as num?)?.toInt() ?? -1;
      final auditStatus = (releaseState == 2 ||
              releaseState == 3 ||
              releaseState == 7)
          ? AuditStatus.offShelf
          : switch (state) {
              0 => AuditStatus.auditing,
              1 => AuditStatus.approved,
              2 => AuditStatus.rejected,
              _ => AuditStatus.unknown,
            };

      return OnlineStatusSnapshot(
        channelId: id,
        queryState: QueryState.success,
        auditStatus: auditStatus,
        versionCode: (audit['versionCode'] as num?)?.toInt() ?? 0,
        versionName: audit['versionName']?.toString() ?? '',
        onShelfVersionCode: (releaseInfo['versionCode'] as num?)?.toInt() ?? 0,
        onShelfVersionName: releaseInfo['versionName']?.toString() ?? '',
        rawResponse: <String, dynamic>{
          'detail': detail,
          'currentRelease': audit,
        },
        updateTime: publishInfo['releaseTime']?.toString() ?? '',
        message: audit['auditMessage']?.toString() ?? '',
        queriedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    final dio = ChannelHttpFactory.create(contentType: Headers.jsonContentType);
    final appId = ctx.entry.value('appId');
    try {
      final token = await _ensureToken(
        dio,
        projectId: ctx.project.id,
        entry: ctx.entry,
        tokenStore: ctx.tokenStore,
        cancelToken: ctx.cancelToken,
      );
      final headers = _authHeaders(token, ctx.entry);

      final detail = Map<String, dynamic>.from(
        _unwrap(
          await dio.get<dynamic>(
            '$_baseUrl/v1/publish/get-app-detail',
            queryParameters: <String, dynamic>{'appId': appId},
            options: Options(headers: headers),
            cancelToken: ctx.cancelToken,
          ),
        ) as Map,
      );

      final languageInfo = ((detail['languageInfo'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

      for (final info in languageInfo) {
        final langId = info['languageId']?.toString() ?? '';
        if (langId != 'zh-CN') continue;

        info['newFeature'] = ctx.publishContext.release.notes.updateDesc;
        await _uploadFiles(
          dio,
          headers: headers,
          appId: appId,
          languageId: langId,
          filePaths: <String>[ctx.channelApkPath],
          fileType: 100, // apk
          phase: ChannelPhase.uploadingApk,
          label: '上传 APK',
          ctx: ctx,
        );

        if (ctx.publishContext.release.notes.iconChanged) {
          final icon512 = ctx.logoPathsBySize[512] ?? ctx.iconPath;
          if (icon512.isNotEmpty && await File(icon512).exists()) {
            await _uploadFiles(
              dio,
              headers: headers,
              appId: appId,
              languageId: langId,
              filePaths: <String>[icon512],
              fileType: 1, // icon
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
            languageId: langId,
            filePaths: ctx.screenshotPaths,
            fileType: 3, // vertical screenshot
            phase: ChannelPhase.uploadingAssets,
            label: '上传截图',
            ctx: ctx,
          );
        }
      }

      ctx.reporter.reportPhase(ChannelPhase.submitting, '更新荣耀版本文案并提交审核');
      _unwrap(
        await dio.post<dynamic>(
          '$_baseUrl/v1/publish/update-language-info',
          queryParameters: <String, dynamic>{'appId': appId},
          data: <String, dynamic>{'languageInfoList': languageInfo},
          options: Options(headers: headers),
          cancelToken: ctx.cancelToken,
        ),
      );

      final releaseType =
          ctx.publishContext.release.releaseType == ReleaseType.scheduled
              ? 3
              : 1;
      _unwrap(
        await dio.post<dynamic>(
          '$_baseUrl/v1/publish/submit-audit',
          queryParameters: <String, dynamic>{'appId': appId},
          data: <String, dynamic>{'releaseType': releaseType},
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
    required String languageId,
    required List<String> filePaths,
    required int fileType,
    required ChannelPhase phase,
    required String label,
    required ChannelExecutionContext ctx,
  }) async {
    final bindingList = <Map<String, dynamic>>[];
    for (final filePath in filePaths) {
      final file = File(filePath);
      final bytes = await file.readAsBytes();
      final fileSha256 = sha256.convert(bytes).toString();
      final option = _unwrap(
        await dio.post<dynamic>(
          '$_baseUrl/v1/publish/get-file-upload-url',
          queryParameters: <String, dynamic>{'appId': appId},
          data: <Map<String, dynamic>>[
            <String, dynamic>{
              'fileName': p.basename(filePath),
              'fileSize': bytes.length,
              'fileSha256': fileSha256,
              'fileType': fileType,
            },
          ],
          options: Options(headers: headers),
          cancelToken: ctx.cancelToken,
        ),
      ) as List;
      final objectId = (option.first['objectId'] as num).toInt();

      _unwrap(
        await dio.post<dynamic>(
          '$_baseUrl/v1/publish/file-upload',
          queryParameters: <String, dynamic>{
            'appId': appId,
            'objectId': objectId,
          },
          data: FormData.fromMap(<String, dynamic>{
            'file': await MultipartFile.fromFile(filePath),
          }),
          options: Options(headers: headers),
          cancelToken: ctx.cancelToken,
          onSendProgress: (sent, total) => ctx.reporter.reportUpload(
            phase,
            sent: sent,
            total: total,
            label: label,
          ),
        ),
      );

      bindingList.add(<String, dynamic>{
        'objectId': objectId,
        'languageId': languageId,
      });
    }

    _unwrap(
      await dio.post<dynamic>(
        '$_baseUrl/v1/publish/update-file-info',
        queryParameters: <String, dynamic>{'appId': appId},
        data: <String, dynamic>{'bindingFileList': bindingList},
        options: Options(headers: headers),
        cancelToken: ctx.cancelToken,
      ),
    );
  }
}
