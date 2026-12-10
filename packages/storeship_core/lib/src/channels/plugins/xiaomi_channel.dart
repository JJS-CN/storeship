import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../domain/online_status.dart';
import '../../domain/pipeline_event.dart';
import '../../domain/project_config.dart';
import '../channel_crypto.dart';
import '../channel_http.dart';
import '../channel_plugin.dart';

class XiaomiChannelPlugin extends ChannelPlugin {
  const XiaomiChannelPlugin();

  static const String _baseUrl = 'https://api.developer.xiaomi.com/devupload';

  @override
  String get id => 'xiaomi';

  @override
  String get displayName => '小米应用商店';

  @override
  String get docsUrl =>
      'https://dev.mi.com/xiaomihyperos/documentation/detail?pId=1134';

  @override
  List<ChannelFieldSchema> get fieldSchemas => const <ChannelFieldSchema>[
        ChannelFieldSchema(key: 'userName', label: '开发者账号 (userName)'),
        ChannelFieldSchema(
          key: 'publicCerFile',
          label: '小米公钥证书 (.cer)',
          type: ChannelFieldType.file,
          allowedExtensions: <String>['cer', 'pem'],
        ),
        ChannelFieldSchema(
          key: 'privateKey',
          label: '开发者私钥 / Password',
          type: ChannelFieldType.secret,
        ),
      ];

  Future<String> _loadPublicPem(ChannelEntry entry, String projectDir) async {
    final stored = entry.value('publicCerFile');
    final cerPath =
        p.isAbsolute(stored) ? stored : p.normalize(p.join(projectDir, stored));
    final file = File(cerPath);
    if (!await file.exists()) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.invalidConfig,
        message: '小米公钥证书文件不存在: $cerPath',
      );
    }
    return XiaomiCrypto.loadPublicKeyFromCerFile(file);
  }

  Map<String, dynamic> _unwrap(Response<dynamic> response) {
    final data = response.data;
    if (data is! Map) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        message: '小米接口返回格式异常',
      );
    }
    final map = Map<String, dynamic>.from(data);
    final result = (map['result'] as num?)?.toInt();
    if (result != null && result != 0) {
      throw ChannelException(
        channelId: id,
        type: ChannelErrorType.apiRejected,
        rawCode: result.toString(),
        message: map['message']?.toString() ?? '小米接口错误 ($result)',
      );
    }
    return map;
  }

  Future<Map<String, dynamic>> _queryRaw(
    Dio dio, {
    required String packageName,
    required ChannelEntry entry,
    required String publicPem,
    CancelToken? cancelToken,
  }) async {
    final requestData = <String, dynamic>{
      'packageName': packageName,
      'userName': entry.value('userName'),
    };
    final requestJson = json.encode(requestData);
    final sigData = <String, dynamic>{
      'password': entry.value('privateKey'),
      'sig': <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'RequestData',
          'hash': md5.convert(utf8.encode(requestJson)).toString(),
        },
      ],
    };
    final sig = XiaomiCrypto.encodeSig(publicPem, sigData);
    final resp = await dio.post<dynamic>(
      '$_baseUrl/dev/query',
      data: FormData.fromMap(<String, dynamic>{
        'RequestData': requestJson,
        'SIG': sig,
      }),
      cancelToken: cancelToken,
    );
    return _unwrap(resp);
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
      final publicPem = await _loadPublicPem(entry, projectDir);
      final data = await _queryRaw(
        dio,
        packageName: project.packageName,
        entry: entry,
        publicPem: publicPem,
        cancelToken: cancelToken,
      );
      final updateVersion = data['updateVersion'] == true;
      final updateInfo = data['updateInfo'] == true;
      final pkgInfo = Map<String, dynamic>.from(data['packageInfo'] as Map? ?? {});
      final canUpdate = updateVersion && updateInfo;

      return OnlineStatusSnapshot(
        channelId: id,
        queryState: QueryState.success,
        auditStatus: canUpdate ? AuditStatus.approved : AuditStatus.auditing,
        versionCode: (pkgInfo['versionCode'] as num?)?.toInt() ?? 0,
        versionName: pkgInfo['versionName']?.toString() ?? '',
        onShelfVersionCode:
            (pkgInfo['onlineVersionCode'] as num?)?.toInt() ?? 0,
        onShelfVersionName: pkgInfo['versionName']?.toString() ?? '',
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
    try {
      final publicPem = await _loadPublicPem(ctx.entry, ctx.projectDir);
      final queryData = await _queryRaw(
        dio,
        packageName: ctx.project.packageName,
        entry: ctx.entry,
        publicPem: publicPem,
        cancelToken: ctx.cancelToken,
      );
      final pkgInfo =
          Map<String, dynamic>.from(queryData['packageInfo'] as Map? ?? {});
      final notes = ctx.publishContext.release.notes;

      final appInfo = <String, dynamic>{
        'appName': pkgInfo['appName']?.toString() ?? ctx.project.name,
        'packageName': ctx.project.packageName,
        'desc': notes.appDesc,
        'brief': notes.brief,
        'updateDesc': notes.updateDesc,
      }..removeWhere((_, v) => v == null || v.toString().isEmpty);

      final requestData = <String, dynamic>{
        'userName': ctx.entry.value('userName'),
        'synchroType': 1, // apkUpdate
        'appInfo': json.encode(appInfo),
      };
      final requestJson = json.encode(requestData);

      final sigItems = <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'RequestData',
          'hash': md5.convert(utf8.encode(requestJson)).toString(),
        },
      ];
      final formMap = <String, dynamic>{
        'RequestData': requestJson,
      };

      final apkFile = File(ctx.channelApkPath);
      formMap['apk'] = await MultipartFile.fromFile(ctx.channelApkPath);
      sigItems.add(<String, dynamic>{
        'name': 'apk',
        'hash': md5.convert(await apkFile.readAsBytes()).toString(),
      });

      if (notes.iconChanged &&
          ctx.iconPath.isNotEmpty &&
          await File(ctx.iconPath).exists()) {
        formMap['icon'] = await MultipartFile.fromFile(ctx.iconPath);
        sigItems.add(<String, dynamic>{
          'name': 'icon',
          'hash': md5.convert(await File(ctx.iconPath).readAsBytes()).toString(),
        });
      }

      for (var i = 0; i < ctx.screenshotPaths.length; i++) {
        final shotPath = ctx.screenshotPaths[i];
        final fieldName = 'screenshot_${i + 1}';
        formMap[fieldName] = await MultipartFile.fromFile(shotPath);
        sigItems.add(<String, dynamic>{
          'name': fieldName,
          'hash': md5.convert(await File(shotPath).readAsBytes()).toString(),
        });
      }

      final sig = XiaomiCrypto.encodeSig(publicPem, <String, dynamic>{
        'password': ctx.entry.value('privateKey'),
        'sig': sigItems,
      });
      formMap['SIG'] = sig;

      ctx.reporter.reportPhase(ChannelPhase.uploadingApk, '正在上传至小米应用商店');
      final resp = await dio.post<dynamic>(
        '$_baseUrl/dev/push',
        data: FormData.fromMap(formMap),
        cancelToken: ctx.cancelToken,
        onSendProgress: (sent, total) => ctx.reporter.reportUpload(
          ChannelPhase.uploadingApk,
          sent: sent,
          total: total,
          label: '上传并提交',
        ),
      );
      _unwrap(resp);
      return 'submitted';
    } catch (e) {
      throw ChannelHttpFactory.wrapError(id, e);
    }
  }
}
