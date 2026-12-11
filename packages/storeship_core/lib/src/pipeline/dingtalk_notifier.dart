import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../channels/channel_http.dart';
import '../domain/project_config.dart';
import 'status_monitor.dart';

/// Delivers [ProjectStatusChangeReport] to a DingTalk custom group robot
/// via Webhook (supports optional HMAC-SHA256 signing when `secret` is set).
class DingTalkWebhookNotifier implements StatusChangeNotifier {
  DingTalkWebhookNotifier({
    required this.settingsProvider,
  });

  final AppSettings Function() settingsProvider;

  @override
  Future<void> notify(ProjectStatusChangeReport report) async {
    final settings = settingsProvider();
    if (settings.dingTalkMode != 'webhook') return;
    final url = settings.dingTalkWebhookUrl.trim();
    if (url.isEmpty) return;

    await sendMarkdown(
      webhookUrl: url,
      secret: settings.dingTalkSecret.trim(),
      title: '[StoreShip] ${report.title}',
      markdown: report.toMarkdown(),
    );
  }

  /// Sends a test notification to verify Webhook URL / signing / keyword setup.
  static Future<void> sendTest({
    required String webhookUrl,
    String secret = '',
  }) async {
    final trimmedUrl = webhookUrl.trim();
    if (trimmedUrl.isEmpty) {
      throw ArgumentError('请先填写钉钉机器人 Webhook URL');
    }
    await sendMarkdown(
      webhookUrl: trimmedUrl,
      secret: secret.trim(),
      title: '[StoreShip] 测试通知',
      markdown: '### ✅ [StoreShip] 钉钉机器人连接成功\n\n'
          '后续渠道审核状态变更将通过此机器人推送。',
    );
  }

  static Future<void> sendMarkdown({
    required String webhookUrl,
    String secret = '',
    required String title,
    required String markdown,
  }) async {
    final signedUrl = buildSignedUrl(webhookUrl, secret: secret);
    final dio = ChannelHttpFactory.create(contentType: Headers.jsonContentType);
    final resp = await dio.post<dynamic>(
      signedUrl,
      data: <String, dynamic>{
        'msgtype': 'markdown',
        'markdown': <String, dynamic>{
          'title': title,
          'text': markdown,
        },
      },
    );

    final data = resp.data;
    if (data is Map) {
      final errCode = (data['errcode'] as num?)?.toInt() ?? 0;
      if (errCode != 0) {
        final errMsg = data['errmsg']?.toString() ?? '未知错误';
        throw StateError('钉钉发送失败 ($errCode): $errMsg');
      }
    }
  }

  /// Appends DingTalk HMAC-SHA256 `timestamp` and `sign` query parameters when
  /// [secret] is non-empty; otherwise returns [webhookUrl] unchanged.
  static String buildSignedUrl(
    String webhookUrl, {
    String secret = '',
    int? timestampMs,
  }) {
    final trimmedSecret = secret.trim();
    if (trimmedSecret.isEmpty) return webhookUrl;

    final ts = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
    final stringToSign = '$ts\n$trimmedSecret';
    final hmac = Hmac(sha256, utf8.encode(trimmedSecret));
    final digest = hmac.convert(utf8.encode(stringToSign));
    final sign = Uri.encodeQueryComponent(base64Encode(digest.bytes));

    final sep = webhookUrl.contains('?') ? '&' : '?';
    return '$webhookUrl${sep}timestamp=$ts&sign=$sign';
  }
}
