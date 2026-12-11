import 'package:dio/dio.dart';

import '../channels/channel_http.dart';
import '../channels/channel_registry.dart';
import '../domain/online_status.dart';
import '../domain/project_config.dart';
import '../storage/project_repository.dart';
import 'status_monitor.dart';

/// Standard 4-variable schema bound in the DingTalk Card Platform template.
class DingTalkCardVariableSpec {
  const DingTalkCardVariableSpec({
    required this.key,
    required this.label,
    required this.example,
  });

  final String key;
  final String label;
  final String example;

  String get placeholder => '\${$key}';
}

/// Delivers and updates DingTalk Interactive Cards using the official OpenAPI:
/// - Token: `POST https://api.dingtalk.com/v1.0/oauth2/accessToken`
/// - Create & deliver: `POST https://api.dingtalk.com/v1.0/card/instances/createAndDeliver`
/// - Update in-place: `PUT https://api.dingtalk.com/v1.0/card/instances`
class DingTalkCardNotifier implements StatusChangeNotifier {
  DingTalkCardNotifier({
    required this.settingsProvider,
    required this.repository,
    required this.registry,
  });

  final AppSettings Function() settingsProvider;
  final ProjectRepository repository;
  final ChannelRegistry registry;

  static const String _apiHost = 'https://api.dingtalk.com';

  static const List<DingTalkCardVariableSpec> templateVariables =
      <DingTalkCardVariableSpec>[
    DingTalkCardVariableSpec(
      key: 'channelsMarkdown',
      label: 'Markdown 富文本组件（含标题、全部渠道状态与更新时间）',
      example: '#### 应用名 v4.6.0 · 审核中 (3/5)\n华为 已上架 4.6.0',
    ),
  ];

  static String _shortName(String channelId, String fallback) =>
      switch (channelId) {
        'huawei' => '华为',
        'honor' => '荣耀',
        'xiaomi' => '小米',
        'oppo' => 'OPPO',
        'vivo' => 'vivo',
        'tencent' => '应用宝',
        'official' => '官网',
        _ => fallback,
      };

  static String? _consoleUrl(String channelId) => switch (channelId) {
        'huawei' =>
          'https://developer.huawei.com/consumer/cn/service/josp/agc/index.html',
        'honor' => 'https://developer.honor.com/cn/console',
        'xiaomi' => 'https://dev.mi.com/console',
        'oppo' => 'https://open.oppomobile.com',
        'vivo' => 'https://dev.vivo.com.cn',
        'tencent' => 'https://open.qq.com',
        _ => null,
      };

  String _cachedToken = '';
  String _cachedTokenAppKey = '';
  int _tokenExpireAtMs = 0;

  @override
  Future<void> notify(ProjectStatusChangeReport report) async {
    final s = settingsProvider();
    if (s.dingTalkMode != 'card') return;
    if (s.dingTalkAppKey.trim().isEmpty ||
        s.dingTalkAppSecret.trim().isEmpty ||
        s.dingTalkRobotCode.trim().isEmpty ||
        s.dingTalkTemplateId.trim().isEmpty ||
        s.dingTalkOpenConversationId.trim().isEmpty) {
      return;
    }

    final releases = repository.listReleases(report.project.id);
    final latestVersionCode =
        releases.isNotEmpty ? releases.first.versionCode : 0;
    final latestVersionName =
        releases.isNotEmpty ? releases.first.versionName : '';
    final outTrackId =
        'storeship_${report.project.id}_${latestVersionCode > 0 ? latestVersionCode : "live"}';

    final cardParams = buildCardParams(
      report: report,
      registry: registry,
      targetVersionName: latestVersionName,
    );

    final token = await _getAccessToken(
      appKey: s.dingTalkAppKey.trim(),
      appSecret: s.dingTalkAppSecret.trim(),
    );

    final cache = repository.loadRuntimeCache(report.project.id);
    final alreadyCreated = cache.cardTrackIds.containsKey(outTrackId);

    if (alreadyCreated) {
      final updated = await _tryUpdateCard(
        accessToken: token,
        outTrackId: outTrackId,
        cardParamMap: cardParams,
      );
      if (updated) return;
    }

    await _createAndDeliverCard(
      accessToken: token,
      templateId: s.dingTalkTemplateId.trim(),
      outTrackId: outTrackId,
      robotCode: s.dingTalkRobotCode.trim(),
      openConversationId: s.dingTalkOpenConversationId.trim(),
      cardParamMap: cardParams,
    );

    await repository.saveRuntimeCache(
      report.project.id,
      cache.withCardTrackId(outTrackId, DateTime.now().millisecondsSinceEpoch),
    );
  }

  /// Builds the 4 standard template variables (`title`, `status`,
  /// `channelsMarkdown`, `updatedAt`) from a [ProjectStatusChangeReport].
  static Map<String, String> buildCardParams({
    required ProjectStatusChangeReport report,
    required ChannelRegistry registry,
    String targetVersionName = '',
  }) {
    final projectName = report.project.name.isEmpty
        ? report.project.packageName
        : report.project.name;

    var ver = targetVersionName.trim();
    if (ver.isEmpty) {
      for (final d in report.diffs) {
        if (d.versionName.isNotEmpty) {
          ver = d.versionName;
          break;
        }
        if (d.onShelfVersionName.isNotEmpty) {
          ver = d.onShelfVersionName;
          break;
        }
      }
    }
    final title = ver.isNotEmpty ? '$projectName v$ver' : projectName;

    final String status;
    if (report.hasAlert) {
      status = '审核异常 (${report.approvedCount}/${report.totalChannels})';
    } else if (report.allApproved) {
      status = '全部已上架 (${report.approvedCount}/${report.totalChannels})';
    } else {
      status = '审核中 (${report.approvedCount}/${report.totalChannels})';
    }

    final updatedAt = _formatTimestamp(report.checkedAt);
    final approvedItems = <String>[];
    final auditingItems = <String>[];
    final alertItems = <String>[];
    final otherItems = <String>[];

    for (final chId in report.monitoredChannelIds) {
      final fallback = registry.byId(chId)?.displayName ?? chId;
      final short = _shortName(chId, fallback);
      final url = _consoleUrl(chId);
      final snap = report.currentStatuses[chId];
      if (snap == null || snap.queryState != QueryState.success) {
        otherItems.add(short);
        continue;
      }
      switch (snap.auditStatus) {
        case AuditStatus.approved:
          approvedItems.add(short);
        case AuditStatus.auditing:
          auditingItems.add(short);
        case AuditStatus.rejected:
        case AuditStatus.offShelf:
          final nameLink = url != null ? '[$short]($url)' : short;
          final tag = snap.auditStatus == AuditStatus.offShelf ? '已下架' : '已驳回';
          final reason = snap.message.trim().replaceAll('\n', ' ');
          alertItems.add(
            '$nameLink · $tag${reason.isNotEmpty ? " — $reason" : ""}',
          );
        case AuditStatus.unknown:
          otherItems.add(short);
      }
    }

    const divider =
        '<font color=common_gray5_color>──────────────────</font>';
    final md = StringBuffer()..writeln('# $title');
    if (report.project.packageName.isNotEmpty) {
      md.writeln(
        '###### <font color=common_gray3_color>${report.project.packageName}</font>',
      );
    }
    md
      ..writeln()
      ..writeln(divider)
      ..writeln();

    if (report.allApproved) {
      md
        ..writeln(
          '##### <font color=common_green1_color>全部渠道已上架 (${report.approvedCount}/${report.totalChannels})</font>',
        )
        ..writeln();
    } else {
      final sections = <String>[];
      if (approvedItems.isNotEmpty) {
        sections.add(
          '##### <font color=common_green1_color>已上架 (${approvedItems.length}/${report.totalChannels})</font>  \n'
          '<font size="12">${approvedItems.join(" · ")}</font>',
        );
      }
      if (auditingItems.isNotEmpty) {
        sections.add(
          '##### <font color=common_orange1_color>审核中 (${auditingItems.length})</font>  \n'
          '<font size="12">${auditingItems.join(" · ")}</font>',
        );
      }
      if (alertItems.isNotEmpty) {
        final lines =
            alertItems.map((e) => '<font size="12">$e</font>').join('  \n');
        sections.add(
          '##### <font color=common_red1_color>审核异常 (${alertItems.length})</font>  \n'
          '$lines',
        );
      }
      if (otherItems.isNotEmpty) {
        sections.add(
          '##### <font color=common_gray3_color>未同步 (${otherItems.length})</font>  \n'
          '<font size="12">${otherItems.join(" · ")}</font>',
        );
      }
      if (sections.isNotEmpty) {
        md
          ..writeln(sections.join('\n\n'))
          ..writeln();
      }
    }

    md
      ..writeln(divider)
      ..writeln('###### <font color=common_gray3_color>更新于 $updatedAt</font>');

    return <String, String>{
      'title': title,
      'status': status,
      'channelsMarkdown': md.toString().trim(),
      'updatedAt': updatedAt,
    };
  }

  /// Sends or updates a live test card for the given [scenario]:
  /// `'auditing'` | `'alert'` | `'allApproved'`.
  /// When [existingOutTrackId] is provided, updates that card in place;
  /// returns the `outTrackId` of the created/updated card.
  static Future<String> sendTest({
    required String appKey,
    required String appSecret,
    required String robotCode,
    required String templateId,
    required String openConversationId,
    String scenario = 'auditing',
    String? existingOutTrackId,
  }) async {
    if (appKey.trim().isEmpty ||
        appSecret.trim().isEmpty ||
        robotCode.trim().isEmpty ||
        templateId.trim().isEmpty ||
        openConversationId.trim().isEmpty) {
      throw ArgumentError('请先填写完整的互动卡片配置（AppKey、AppSecret、RobotCode、模板 ID、群会话 ID）');
    }

    final token = await fetchAccessToken(
      appKey: appKey.trim(),
      appSecret: appSecret.trim(),
    );
    final outTrackId = (existingOutTrackId != null &&
            existingOutTrackId.trim().isNotEmpty)
        ? existingOutTrackId.trim()
        : 'storeship_test_${DateTime.now().millisecondsSinceEpoch}';
    final updatedAt = _formatTimestamp(DateTime.now());
    const divider =
        '<font color=common_gray5_color>──────────────────</font>';

    final String body;
    final String statusText;
    switch (scenario) {
      case 'allApproved':
        statusText = '全部已上架 (5/5)';
        body = '# StoreShip 测试 v1.0.0\n'
            '###### <font color=common_gray3_color>com.example.storeship</font>\n\n'
            '$divider\n\n'
            '##### <font color=common_green1_color>全部渠道已上架 (5/5)</font>\n\n'
            '$divider\n'
            '###### <font color=common_gray3_color>更新于 $updatedAt</font>';
      case 'alert':
        statusText = '审核异常 (3/5)';
        body = '# StoreShip 测试 v1.0.0\n'
            '###### <font color=common_gray3_color>com.example.storeship</font>\n\n'
            '$divider\n\n'
            '##### <font color=common_green1_color>已上架 (3/5)</font>  \n'
            '<font size="12">华为 · 荣耀 · OPPO</font>\n\n'
            '##### <font color=common_orange1_color>审核中 (1)</font>  \n'
            '<font size="12">小米</font>\n\n'
            '##### <font color=common_red1_color>审核异常 (1)</font>  \n'
            '<font size="12">[应用宝](https://open.qq.com) · 已驳回 — 测试示例原因</font>\n\n'
            '$divider\n'
            '###### <font color=common_gray3_color>更新于 $updatedAt</font>';
      default:
        statusText = '审核中 (3/5)';
        body = '# StoreShip 测试 v1.0.0\n'
            '###### <font color=common_gray3_color>com.example.storeship</font>\n\n'
            '$divider\n\n'
            '##### <font color=common_green1_color>已上架 (3/5)</font>  \n'
            '<font size="12">华为 · 荣耀 · OPPO</font>\n\n'
            '##### <font color=common_orange1_color>审核中 (2)</font>  \n'
            '<font size="12">小米 · 应用宝</font>\n\n'
            '$divider\n'
            '###### <font color=common_gray3_color>更新于 $updatedAt</font>';
    }

    final params = <String, String>{
      'title': 'StoreShip 测试 v1.0.0',
      'status': statusText,
      'channelsMarkdown': body,
      'updatedAt': updatedAt,
    };

    if (existingOutTrackId != null && existingOutTrackId.trim().isNotEmpty) {
      final updated = await _tryUpdateCard(
        accessToken: token,
        outTrackId: outTrackId,
        cardParamMap: params,
      );
      if (updated) return outTrackId;
    }

    await _createAndDeliverCard(
      accessToken: token,
      templateId: templateId.trim(),
      outTrackId: outTrackId,
      robotCode: robotCode.trim(),
      openConversationId: openConversationId.trim(),
      cardParamMap: params,
    );
    return outTrackId;
  }

  Future<String> _getAccessToken({
    required String appKey,
    required String appSecret,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_cachedToken.isNotEmpty &&
        _cachedTokenAppKey == appKey &&
        now < _tokenExpireAtMs) {
      return _cachedToken;
    }
    final token = await fetchAccessToken(appKey: appKey, appSecret: appSecret);
    _cachedToken = token;
    _cachedTokenAppKey = appKey;
    _tokenExpireAtMs = now + const Duration(minutes: 110).inMilliseconds;
    return token;
  }

  static Future<String> fetchAccessToken({
    required String appKey,
    required String appSecret,
  }) async {
    final dio = ChannelHttpFactory.create(contentType: Headers.jsonContentType);
    try {
      final resp = await dio.post<dynamic>(
        '$_apiHost/v1.0/oauth2/accessToken',
        data: <String, dynamic>{
          'appKey': appKey,
          'appSecret': appSecret,
        },
      );
      final data = resp.data;
      if (data is Map && data['accessToken'] != null) {
        return data['accessToken'].toString();
      }
      throw StateError('获取钉钉 AccessToken 失败: $data');
    } on DioException catch (e) {
      throw StateError('获取钉钉 AccessToken 失败: ${_extractError(e)}');
    }
  }

  static Future<void> _createAndDeliverCard({
    required String accessToken,
    required String templateId,
    required String outTrackId,
    required String robotCode,
    required String openConversationId,
    required Map<String, String> cardParamMap,
  }) async {
    final dio = ChannelHttpFactory.create(contentType: Headers.jsonContentType);
    final spaceId = openConversationId.startsWith('dtv1.card//')
        ? openConversationId
        : 'dtv1.card//IM_GROUP.$openConversationId';
    try {
      await dio.post<dynamic>(
        '$_apiHost/v1.0/card/instances/createAndDeliver',
        options: Options(
          headers: <String, dynamic>{
            'x-acs-dingtalk-access-token': accessToken,
          },
        ),
        data: <String, dynamic>{
          'cardTemplateId': templateId,
          'outTrackId': outTrackId,
          'cardData': <String, dynamic>{
            'cardParamMap': cardParamMap,
          },
          'imGroupOpenSpaceModel': <String, dynamic>{
            'supportForward': true,
          },
          'imGroupOpenDeliverModel': <String, dynamic>{
            'robotCode': robotCode,
          },
          'openSpaceId': spaceId,
        },
      );
    } on DioException catch (e) {
      throw StateError('发送钉钉互动卡片失败: ${_extractError(e)}');
    }
  }

  static Future<bool> _tryUpdateCard({
    required String accessToken,
    required String outTrackId,
    required Map<String, String> cardParamMap,
  }) async {
    final dio = ChannelHttpFactory.create(contentType: Headers.jsonContentType);
    try {
      await dio.put<dynamic>(
        '$_apiHost/v1.0/card/instances',
        options: Options(
          headers: <String, dynamic>{
            'x-acs-dingtalk-access-token': accessToken,
          },
        ),
        data: <String, dynamic>{
          'outTrackId': outTrackId,
          'cardData': <String, dynamic>{
            'cardParamMap': cardParamMap,
          },
        },
      );
      return true;
    } on DioException {
      return false;
    }
  }

  static String _extractError(DioException e) {
    final data = e.response?.data;
    if (data is Map) {
      final code = data['code'] ?? data['errcode'];
      final msg = data['message'] ?? data['errmsg'];
      if (msg != null) return code != null ? '($code) $msg' : msg.toString();
    }
    return e.message ?? e.toString();
  }

  static String _formatTimestamp(DateTime dt) {
    final l = dt.toLocal();
    final y = l.year.toString().padLeft(4, '0');
    final m = l.month.toString().padLeft(2, '0');
    final d = l.day.toString().padLeft(2, '0');
    final hh = l.hour.toString().padLeft(2, '0');
    final mm = l.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }
}
