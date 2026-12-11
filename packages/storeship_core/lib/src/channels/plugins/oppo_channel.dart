import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../domain/online_status.dart';
import '../../domain/pipeline_event.dart';
import '../../domain/project_config.dart';
import '../../domain/release_record.dart';
import '../channel_crypto.dart';
import '../channel_http.dart';
import '../channel_plugin.dart';

class OppoChannelPlugin extends ChannelPlugin {
  const OppoChannelPlugin();

  static const String _baseUrl = 'https://oop-openapi-cn.heytapmobi.com';

  @override
  String get id => 'oppo';

  @override
  String get displayName => 'OPPO 软件商店';

  @override
  String get docsUrl =>
      'https://open.oppomobile.com/documentation/page/info?id=10998';

  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[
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

    final resp = await dio.get<dynamic>(
      '$_baseUrl/developer/v1/token',
      queryParameters: <String, dynamic>{
        'client_id': entry.value('clientId'),
        'client_secret': entry.value('clientSecret'),
      },
      cancelToken: cancelToken,
    );
    final data = _unwrap(resp);
    final token = data['access_token']?.toString() ?? '';
    if (token.isEmpty) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.authFailed,
        message: '获取 OPPO AccessToken 失败',
      );
    }
    final expireInSec = (data['expire_in'] as num?)?.toInt() ?? 0;
    final expireAtMs = expireInSec > 1000000000
        ? expireInSec * 1000
        : DateTime.now()
            .add(Duration(seconds: expireInSec > 0 ? expireInSec : 3600))
            .millisecondsSinceEpoch;
    await tokenStore.write(
      projectId,
      id,
      ChannelTokenCache(accessToken: token, expireAtMs: expireAtMs),
    );
    return token;
  }

  Map<String, dynamic> _signedParams(
    Map<String, dynamic> params,
    String accessToken,
    String clientSecret,
  ) {
    final payload = <String, dynamic>{
      'timestamp': (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString(),
      'access_token': accessToken,
      ...params,
    };
    OppoSigner.sign(payload, clientSecret);
    return payload;
  }

  Map<String, dynamic> _unwrap(Response<dynamic> response) {
    final data = response.data;
    if (data is! Map) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        message: 'OPPO 接口返回格式异常',
      );
    }
    final errno = (data['errno'] as num?)?.toInt();
    if (errno != 0) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        rawCode: errno?.toString(),
        message: data['message']?.toString() ?? 'OPPO 接口错误 ($errno)',
      );
    }
    final inner = data['data'];
    return inner is Map ? Map<String, dynamic>.from(inner) : <String, dynamic>{};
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
    final dio = ChannelHttpFactory.create(
      contentType: 'application/x-www-form-urlencoded;charset=UTF-8',
    );
    try {
      final token = await _ensureToken(
        dio,
        projectId: project.id,
        entry: entry,
        tokenStore: tokenStore,
        cancelToken: cancelToken,
      );
      final params = _signedParams(
        <String, dynamic>{'pkg_name': project.packageName},
        token,
        entry.value('clientSecret'),
      );
      final result = _unwrap(
        await dio.get<dynamic>(
          '$_baseUrl/resource/v1/app/info',
          queryParameters: params,
          cancelToken: cancelToken,
        ),
      );
      final isFreeze = result['is_freeze']?.toString() == '1';
      final auditStatusCode =
          int.tryParse(result['audit_status']?.toString() ?? '') ?? -1;
      final auditStatus = isFreeze
          ? AuditStatus.offShelf
          : switch (auditStatusCode) {
              1 => AuditStatus.auditing,
              2 || 111 => AuditStatus.approved,
              3 || 444 => AuditStatus.rejected,
              5 => AuditStatus.offShelf,
              _ => AuditStatus.unknown,
            };
      final versionCode =
          int.tryParse(result['version_code']?.toString() ?? '') ?? 0;
      final versionName = result['version_name']?.toString() ?? '';
      final freezeReason = result['freeze_reason']?.toString() ?? '';
      final freezeAdvice = result['freeze_advice']?.toString() ?? '';
      final refuseAdvice = result['refuse_advice']?.toString() ?? '';
      final refuseFile = result['refuse_file']?.toString() ?? '';
      final refuseList =
          (result['refuse_reason_with_sugg'] as List?)?.join(', ') ?? '';
      final message = <String>[
        if (isFreeze) freezeReason,
        if (isFreeze) freezeAdvice,
        refuseAdvice,
        refuseFile,
        refuseList,
      ].where((s) => s.trim().isNotEmpty).join(' | ');

      return OnlineStatusSnapshot(
        channelId: id,
        queryState: QueryState.success,
        auditStatus: auditStatus,
        versionCode: versionCode,
        versionName: versionName,
        rawResponse: result,
        onShelfVersionCode:
            auditStatus == AuditStatus.approved ? versionCode : 0,
        onShelfVersionName:
            auditStatus == AuditStatus.approved ? versionName : '',
        updateTime: result['update_time']?.toString() ?? '',
        message: message,
        queriedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    final dio = ChannelHttpFactory.create(
      contentType: 'application/x-www-form-urlencoded;charset=UTF-8',
    );
    final secret = ctx.entry.value('clientSecret');
    try {
      final token = await _ensureToken(
        dio,
        projectId: ctx.project.id,
        entry: ctx.entry,
        tokenStore: ctx.tokenStore,
        cancelToken: ctx.cancelToken,
      );

      final onlineInfo = _unwrap(
        await dio.get<dynamic>(
          '$_baseUrl/resource/v1/app/info',
          queryParameters: _signedParams(
            <String, dynamic>{'pkg_name': ctx.project.packageName},
            token,
            secret,
          ),
          cancelToken: ctx.cancelToken,
        ),
      );

      final appInfo = <String, dynamic>{
        'pkg_name': onlineInfo['pkg_name'],
        'apk_url': onlineInfo['apk_url'],
        'app_name': onlineInfo['app_name'],
        'second_category_id': onlineInfo['second_category_id'],
        'third_category_id': onlineInfo['third_category_id'],
        'summary': onlineInfo['summary'],
        'detail_desc': onlineInfo['detail_desc'],
        'privacy_source_url': onlineInfo['privacy_source_url'],
        'icon_url': onlineInfo['icon_url'],
        'pic_url': onlineInfo['pic_url'],
        'test_desc': onlineInfo['test_desc'],
        'copyright_url': onlineInfo['copyright_url'],
        'icp_url': onlineInfo['icp_url'],
        'special_url': onlineInfo['special_url'],
        'special_file_url': onlineInfo['special_file_url'],
        'business_username': onlineInfo['business_username'],
        'business_email': onlineInfo['business_email'],
        'business_mobile': onlineInfo['business_mobile'],
      };

      final apkUrl = await _uploadFile(
        dio,
        token: token,
        secret: secret,
        filePath: ctx.channelApkPath,
        type: 'apk',
        phase: ChannelPhase.uploadingApk,
        label: '上传 APK',
        ctx: ctx,
      );
      final apkMd5 =
          md5.convert(await File(ctx.channelApkPath).readAsBytes()).toString();
      appInfo['apk_url'] = json.encode(<Map<String, dynamic>>[
        <String, dynamic>{'url': apkUrl, 'md5': apkMd5, 'cpu_code': 0},
      ]);

      if (ctx.publishContext.release.notes.iconChanged) {
        final icon512 = ctx.logoPathsBySize[512] ?? ctx.iconPath;
        if (icon512.isNotEmpty && await File(icon512).exists()) {
          appInfo['icon_url'] = await _uploadFile(
            dio,
            token: token,
            secret: secret,
            filePath: icon512,
            type: 'photo',
            phase: ChannelPhase.uploadingAssets,
            label: '上传图标',
            ctx: ctx,
          );
        }
      }

      if (ctx.screenshotPaths.isNotEmpty) {
        final urls = <String>[];
        for (final shot in ctx.screenshotPaths) {
          urls.add(
            await _uploadFile(
              dio,
              token: token,
              secret: secret,
              filePath: shot,
              type: 'photo',
              phase: ChannelPhase.uploadingAssets,
              label: '上传截图',
              ctx: ctx,
            ),
          );
        }
        appInfo['pic_url'] = urls.join(',');
      }

      appInfo['version_code'] = ctx.publishContext.release.versionCode;
      appInfo['update_desc'] = ctx.publishContext.release.notes.updateDesc;
      appInfo['online_type'] =
          ctx.publishContext.release.releaseType == ReleaseType.scheduled
              ? 2
              : 1;
      appInfo.removeWhere((_, v) => v == null);

      ctx.reporter.reportPhase(ChannelPhase.submitting, '提交 OPPO 审核');
      _unwrap(
        await dio.post<dynamic>(
          '$_baseUrl/resource/v1/app/upd',
          data: _signedParams(appInfo, token, secret),
          cancelToken: ctx.cancelToken,
        ),
      );
      return 'submitted';
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }

  Future<String> _uploadFile(
    Dio dio, {
    required String token,
    required String secret,
    required String filePath,
    required String type,
    required ChannelPhase phase,
    required String label,
    required ChannelExecutionContext ctx,
  }) async {
    final option = _unwrap(
      await dio.get<dynamic>(
        '$_baseUrl/resource/v1/upload/get-upload-url',
        queryParameters: _signedParams(<String, dynamic>{}, token, secret),
        cancelToken: ctx.cancelToken,
      ),
    );
    final uploadUrl = option['upload_url'].toString();
    final sign = option['sign'].toString();

    final uploadDio = ChannelHttpFactory.create(
      contentType: 'multipart/form-data',
    );
    final resp = await uploadDio.post<dynamic>(
      uploadUrl,
      data: FormData.fromMap(<String, dynamic>{
        'type': type,
        'sign': sign,
        'file': await MultipartFile.fromFile(filePath),
      }),
      cancelToken: ctx.cancelToken,
      onSendProgress: (sent, total) => ctx.reporter.reportUpload(
        phase,
        sent: sent,
        total: total,
        label: label,
      ),
    );
    final data = _unwrap(resp);
    return data['url'].toString();
  }
}
