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

class VivoChannelPlugin extends ChannelPlugin {
  const VivoChannelPlugin();

  static const String _baseUrl = 'https://developer-api.vivo.com.cn/router/rest';

  @override
  String get id => 'vivo';

  @override
  String get displayName => 'vivo 应用商店';

  @override
  String get docsUrl =>
      'https://dev.vivo.com.cn/documentCenter/doc/327';

  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[
        ChannelFieldSchema(key: 'appId', label: 'App ID'),
        ChannelFieldSchema(key: 'accessKey', label: 'Access Key'),
        ChannelFieldSchema(
          key: 'accessSecret',
          label: 'Access Secret',
          type: ChannelFieldType.secret,
        ),
      ];

  Map<String, dynamic> _signedBody(
    Map<String, dynamic> params,
    ChannelEntry entry,
  ) {
    final payload = <String, dynamic>{
      'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      'access_key': entry.value('accessKey'),
      'format': 'json',
      'v': '1.0',
      'sign_method': 'HMAC-SHA256',
      'target_app_key': 'developer',
      ...params,
    };
    VivoSigner.sign(payload, entry.value('accessSecret'));
    return payload;
  }

  Map<String, dynamic> _unwrap(Response<dynamic> response) {
    final data = response.data;
    if (data is! Map) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        message: 'vivo 接口返回格式异常',
      );
    }
    final code = (data['code'] as num?)?.toInt();
    if (code != 0) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        rawCode: code?.toString(),
        message: data['message']?.toString() ?? 'vivo 接口错误 ($code)',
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
      contentType: Headers.formUrlEncodedContentType,
    );
    try {
      final detail = _unwrap(
        await dio.post<dynamic>(
          _baseUrl,
          data: _signedBody(
            <String, dynamic>{
              'method': 'app.query.details',
              'packageName': project.packageName,
            },
            entry,
          ),
          cancelToken: cancelToken,
        ),
      );
      final versionCode =
          int.tryParse(detail['versionCode']?.toString() ?? '') ?? 0;
      final versionName = detail['versionName']?.toString() ?? '';
      final auditCode = (detail['status'] as num?)?.toInt() ?? -1;
      final unPassReason = detail['unPassReason']?.toString() ?? '';

      var onShelfVersionCode = 0;
      var onShelfVersionName = '';
      Map<String, dynamic>? storeDetailRaw;
      try {
        final storeResp = await dio.post<dynamic>(
          'https://h5-api.appstore.vivo.com.cn/detailInfo',
          data: <String, dynamic>{'appId': entry.value('appId')},
          options: Options(
            headers: const <String, String>{
              'Content-Type':
                  'application/x-www-form-urlencoded;charset=UTF-8',
            },
          ),
          cancelToken: cancelToken,
        );
        if (storeResp.data is Map) {
          storeDetailRaw = Map<String, dynamic>.from(storeResp.data as Map);
          onShelfVersionCode = int.tryParse(
                storeDetailRaw['version_code']?.toString() ?? '',
              ) ??
              0;
          onShelfVersionName = storeDetailRaw['version_name']?.toString() ?? '';
        }
      } catch (_) {
        // Fallback if public detailInfo endpoint is unreachable.
      }

      final auditStatus = switch (auditCode) {
        2 => AuditStatus.auditing,
        3 => AuditStatus.approved,
        4 => AuditStatus.rejected,
        _ => AuditStatus.unknown,
      };

      return OnlineStatusSnapshot(
        channelId: id,
        queryState: QueryState.success,
        rawResponse: <String, dynamic>{
          'openApiDetail': detail,
          if (storeDetailRaw != null) 'storeDetailInfo': storeDetailRaw,
        },
        auditStatus: auditStatus,
        versionCode: versionCode,
        versionName: versionName,
        onShelfVersionCode: onShelfVersionCode,
        onShelfVersionName: onShelfVersionName,
        message: unPassReason,
        queriedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    final dio = ChannelHttpFactory.create();
    try {
      final apkMd5 =
          md5.convert(await File(ctx.channelApkPath).readAsBytes()).toString();

      final apkParams = _signedBody(
        <String, dynamic>{
          'method': 'app.upload.apk.app',
          'packageName': ctx.project.packageName,
          'fileMd5': apkMd5,
        },
        ctx.entry,
      );
      apkParams['file'] = await MultipartFile.fromFile(ctx.channelApkPath);

      final apkResp = _unwrap(
        await dio.post<dynamic>(
          _baseUrl,
          data: FormData.fromMap(apkParams),
          cancelToken: ctx.cancelToken,
          onSendProgress: (sent, total) => ctx.reporter.reportUpload(
            ChannelPhase.uploadingApk,
            sent: sent,
            total: total,
            label: '上传 APK',
          ),
        ),
      );
      final apkId = apkResp['serialnumber'].toString();

      String? iconId;
      if (ctx.publishContext.release.notes.iconChanged &&
          ctx.iconPath.isNotEmpty &&
          await File(ctx.iconPath).exists()) {
        final iconParams = _signedBody(
          <String, dynamic>{
            'method': 'app.upload.icon',
            'packageName': ctx.project.packageName,
          },
          ctx.entry,
        );
        iconParams['file'] = await MultipartFile.fromFile(ctx.iconPath);
        final iconResp = _unwrap(
          await dio.post<dynamic>(
            _baseUrl,
            data: FormData.fromMap(iconParams),
            cancelToken: ctx.cancelToken,
            onSendProgress: (sent, total) => ctx.reporter.reportUpload(
              ChannelPhase.uploadingAssets,
              sent: sent,
              total: total,
              label: '上传图标',
            ),
          ),
        );
        iconId = iconResp['serialnumber']?.toString();
      }

      final screenshotIds = <String>[];
      for (final shot in ctx.screenshotPaths) {
        final shotParams = _signedBody(
          <String, dynamic>{
            'method': 'app.upload.screenshot',
            'packageName': ctx.project.packageName,
          },
          ctx.entry,
        );
        shotParams['file'] = await MultipartFile.fromFile(shot);
        final shotResp = _unwrap(
          await dio.post<dynamic>(
            _baseUrl,
            data: FormData.fromMap(shotParams),
            cancelToken: ctx.cancelToken,
            onSendProgress: (sent, total) => ctx.reporter.reportUpload(
              ChannelPhase.uploadingAssets,
              sent: sent,
              total: total,
              label: '上传截图',
            ),
          ),
        );
        screenshotIds.add(shotResp['serialnumber'].toString());
      }

      ctx.reporter.reportPhase(ChannelPhase.submitting, '提交 vivo 审核');
      final submitParams = _signedBody(
        <String, dynamic>{
          'method': 'app.sync.update.app',
          'packageName': ctx.project.packageName,
          'versionCode': ctx.publishContext.release.versionCode,
          'apk': apkId,
          'fileMd5': apkMd5,
          if (iconId != null && iconId.isNotEmpty) 'icon': iconId,
          if (screenshotIds.isNotEmpty) 'screenshot': screenshotIds.join(','),
          'updateDesc': ctx.publishContext.release.notes.updateDesc,
          'onlineType':
              ctx.publishContext.release.releaseType == ReleaseType.scheduled
                  ? 2
                  : 1,
        },
        ctx.entry,
      );
      _unwrap(
        await dio.post<dynamic>(
          _baseUrl,
          data: FormData.fromMap(submitParams),
          cancelToken: ctx.cancelToken,
        ),
      );
      return 'submitted';
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }
}
