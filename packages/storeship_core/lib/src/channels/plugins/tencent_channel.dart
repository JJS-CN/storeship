import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../domain/online_status.dart';
import '../../domain/pipeline_event.dart';
import '../../domain/project_config.dart';
import '../../domain/release_record.dart';
import '../channel_crypto.dart';
import '../channel_http.dart';
import '../channel_plugin.dart';

class TencentChannelPlugin extends ChannelPlugin {
  const TencentChannelPlugin();

  static const String _baseUrl =
      'https://p.open.qq.com/open_file/developer_api';

  @override
  String get id => 'tencent';

  @override
  String get displayName => '腾讯应用宝';

  @override
  String get docsUrl =>
      'https://wikinew.open.qq.com/index.html#/iwiki/4015262492';

  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[
        ChannelFieldSchema(key: 'appId', label: 'App ID'),
        ChannelFieldSchema(key: 'userId', label: 'User ID'),
        ChannelFieldSchema(
          key: 'secretKey',
          label: 'Secret Key',
          type: ChannelFieldType.secret,
        ),
      ];

  Map<String, dynamic> _signedBody(
    Map<String, dynamic> params,
    ProjectConfig project,
    ChannelEntry entry,
  ) {
    final payload = <String, dynamic>{
      'timestamp': (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString(),
      'user_id': entry.value('userId'),
      'pkg_name': project.packageName,
      'app_id': entry.value('appId'),
      ...params,
    };
    TencentSigner.sign(payload, entry.value('secretKey'));
    return payload;
  }

  Map<String, dynamic> _unwrap(Response<dynamic> response) {
    final data = response.data;
    if (data is! Map) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        message: '应用宝接口返回格式异常',
      );
    }
    final map = Map<String, dynamic>.from(data);
    final ret = (map['ret'] as num?)?.toInt();
    if (ret != null && ret != 0) {
      final msg = map['msg']?.toString().trim() ?? '';
      final message = map['message']?.toString().trim() ?? '';
      final detail = msg.isNotEmpty
          ? msg
          : (message.isNotEmpty ? message : '应用宝接口错误 ($ret)');
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        rawCode: ret.toString(),
        message: detail,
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
    final dio = ChannelHttpFactory.create(
      contentType: Headers.formUrlEncodedContentType,
    );
    try {
      final webInfo = await TencentSigner.fetchAppInfoFromWeb(
        project.packageName,
        cancelToken: cancelToken,
      );
      final result = _unwrap(
        await dio.post<dynamic>(
          '$_baseUrl/query_app_update_status',
          data: _signedBody(<String, dynamic>{}, project, entry),
          cancelToken: cancelToken,
        ),
      );
      final auditCode = (result['audit_status'] as num?)?.toInt() ?? -1;
      final auditReason = result['audit_reason']?.toString() ?? '';
      final auditStatus = switch (auditCode) {
        1 => AuditStatus.auditing,
        3 => AuditStatus.approved,
        2 => AuditStatus.rejected,
        _ => AuditStatus.unknown,
      };

      final versionName = webInfo['versionName'] ?? '';
      var approxVersionCode = 0;
      if (versionName.isNotEmpty) {
        final digits =
            versionName.replaceAll('.', '').replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.isNotEmpty) {
          final targetLen = (referenceVersionCode != null &&
                  referenceVersionCode > 0)
              ? referenceVersionCode.toString().length
              : digits.length;
          approxVersionCode =
              int.tryParse(digits.padRight(targetLen, '0')) ?? 0;
        }
      }

      return OnlineStatusSnapshot(
        channelId: id,
        queryState: QueryState.success,
        auditStatus: auditStatus,
        onShelfVersionName: versionName,
        onShelfVersionCode: approxVersionCode,
        updateTime: webInfo['updateTime'] ?? '',
        message: TencentSigner.stripHtml(auditReason),
        queriedAtMs: DateTime.now().millisecondsSinceEpoch,
        rawResponse: <String, dynamic>{
          'webInfo': webInfo,
          'openApiResult': result,
        },
      );
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }

  @override
  Future<String> publish(ChannelExecutionContext ctx) async {
    final dio = ChannelHttpFactory.create(
      contentType: Headers.formUrlEncodedContentType,
    );
    try {
      final apkMd5 =
          md5.convert(await File(ctx.channelApkPath).readAsBytes()).toString();
      final apkId = await _uploadFile(
        dio,
        filePath: ctx.channelApkPath,
        fileType: 'apk',
        phase: ChannelPhase.uploadingApk,
        label: '上传 APK',
        ctx: ctx,
      );

      String? iconId;
      if (ctx.publishContext.release.notes.iconChanged &&
          ctx.iconPath.isNotEmpty &&
          await File(ctx.iconPath).exists()) {
        iconId = await _uploadFile(
          dio,
          filePath: ctx.iconPath,
          fileType: 'img',
          phase: ChannelPhase.uploadingAssets,
          label: '上传图标',
          ctx: ctx,
        );
      }

      final snapshotIds = <String>[];
      for (final shot in ctx.screenshotPaths) {
        snapshotIds.add(
          await _uploadFile(
            dio,
            filePath: shot,
            fileType: 'img',
            phase: ChannelPhase.uploadingAssets,
            label: '上传截图',
            ctx: ctx,
          ),
        );
      }

      ctx.reporter.reportPhase(ChannelPhase.submitting, '提交应用宝审核');
      final body = _signedBody(
        <String, dynamic>{
          'feature': ctx.publishContext.release.notes.updateDesc,
          'apk32_flag': 2,
          'apk64_flag': 1,
          'apk64_file_serial_number': apkId,
          'apk64_file_md5': apkMd5,
          if (iconId != null && iconId.isNotEmpty)
            'icon_file_serial_number': iconId,
          if (snapshotIds.isNotEmpty)
            'snapshots_file_serial_number': snapshotIds.join('|'),
          'deploy_type':
              ctx.publishContext.release.releaseType == ReleaseType.scheduled
                  ? 2
                  : 1,
        },
        ctx.project,
        ctx.entry,
      );
      _unwrap(
        await dio.post<dynamic>(
          '$_baseUrl/update_app',
          data: body,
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
    required String filePath,
    required String fileType,
    required ChannelPhase phase,
    required String label,
    required ChannelExecutionContext ctx,
  }) async {
    final option = _unwrap(
      await dio.post<dynamic>(
        '$_baseUrl/get_file_upload_info',
        data: _signedBody(
          <String, dynamic>{
            'file_type': fileType,
            'file_name': p.basename(filePath),
          },
          ctx.project,
          ctx.entry,
        ),
        cancelToken: ctx.cancelToken,
      ),
    );
    final uploadUrl = option['pre_sign_url'].toString();
    final serialNumber = option['serial_number'].toString();

    final file = File(filePath);
    final length = await file.length();
    final uploadDio = ChannelHttpFactory.create(
      contentType: 'application/octet-stream',
    );
    await uploadDio.put<dynamic>(
      uploadUrl,
      data: file.openRead(),
      options: Options(headers: <String, dynamic>{'Content-Length': length}),
      cancelToken: ctx.cancelToken,
      onSendProgress: (sent, total) => ctx.reporter.reportUpload(
        phase,
        sent: sent,
        total: total > 0 ? total : length,
        label: label,
      ),
    );
    return serialNumber;
  }
}
