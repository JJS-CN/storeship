import 'package:dio/dio.dart';

import '../domain/pipeline_event.dart';

/// Shared HTTP client factory and exception normalizer for all channel plugins.
class ChannelHttpFactory {
  const ChannelHttpFactory._();

  static Dio create({
    String? baseUrl,
    String? contentType,
    Duration connectTimeout = const Duration(seconds: 20),
    Duration receiveTimeout = const Duration(seconds: 120),
    Duration sendTimeout = const Duration(minutes: 10),
  }) {
    return Dio(
      BaseOptions(
        baseUrl: baseUrl ?? '',
        contentType: contentType,
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        sendTimeout: sendTimeout,
      ),
    );
  }

  /// Converts any [DioException] or generic error into a [ChannelException].
  static ChannelException wrapError(String channelId, Object error) {
    if (error is ChannelException) return error;
    if (error is DioException) {
      if (error.type == DioExceptionType.cancel) {
        return ChannelException(
          channelId: channelId,
          type: ChannelErrorType.cancelled,
          message: '任务已取消',
          cause: error,
        );
      }
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.connectionError) {
        return ChannelException(
          channelId: channelId,
          type: ChannelErrorType.networkError,
          message: '网络请求超时或连接失败: ${error.message ?? error.type.name}',
          cause: error,
        );
      }
      final statusCode = error.response?.statusCode;
      if (statusCode == 401 || statusCode == 403) {
        return ChannelException(
          channelId: channelId,
          type: ChannelErrorType.authFailed,
          message: '鉴权失败 (HTTP $statusCode): ${error.message ?? ""}',
          rawCode: statusCode?.toString(),
          cause: error,
        );
      }
      return ChannelException(
        channelId: channelId,
        type: ChannelErrorType.apiRejected,
        message: error.message ?? '接口请求失败 (HTTP $statusCode)',
        rawCode: statusCode?.toString(),
        cause: error,
      );
    }
    return ChannelException(
      channelId: channelId,
      type: ChannelErrorType.unknown,
      message: error.toString(),
      cause: error,
    );
  }

  /// Redacts sensitive keys before writing request payloads to logs.
  static Map<String, dynamic> redactSensitive(Map<String, dynamic> input) {
    const sensitiveTokens = <String>[
      'secret',
      'password',
      'token',
      'private',
      'sign',
      'sig',
      'authorization',
    ];
    return input.map((key, value) {
      final lower = key.toLowerCase();
      final isSensitive = sensitiveTokens.any(lower.contains);
      return MapEntry<String, dynamic>(key, isSensitive ? '***' : value);
    });
  }
}
