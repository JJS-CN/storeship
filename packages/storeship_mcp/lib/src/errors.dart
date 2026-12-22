/// Structured tool-level error returned to the MCP client as `isError: true`.
class ToolException implements Exception {
  const ToolException(this.code, this.message, {this.details});

  final String code;
  final String message;
  final Map<String, dynamic>? details;

  ToolException redacted(String Function(String) redact) => ToolException(
        code,
        redact(message),
        details: details == null ? null : _redactMap(details!, redact),
      );

  static Map<String, dynamic> _redactMap(
    Map<String, dynamic> map,
    String Function(String) redact,
  ) {
    return map.map((key, value) {
      if (value is String) return MapEntry(key, redact(value));
      if (value is List) {
        return MapEntry(
          key,
          value.map((e) => e is String ? redact(e) : e).toList(),
        );
      }
      if (value is Map) {
        return MapEntry(
          key,
          _redactMap(Map<String, dynamic>.from(value), redact),
        );
      }
      return MapEntry(key, value);
    });
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'code': code,
        'message': message,
        if (details != null && details!.isNotEmpty) 'details': details,
      };

  @override
  String toString() => 'ToolException($code): $message';
}

/// Per-call context supplied by the MCP transport (e.g. progress token).
class ToolCallContext {
  const ToolCallContext({
    this.progressToken,
    this.emitProgress,
  });

  final Object? progressToken;

  /// Emits an MCP `notifications/progress` message. [progress] must increase
  /// monotonically for a given token.
  final void Function(String message, int progress)? emitProgress;
}
