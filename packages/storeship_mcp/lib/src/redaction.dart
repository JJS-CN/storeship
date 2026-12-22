import 'package:storeship_core/storeship_core.dart';

/// Redacts credentials, passwords, tokens, keystore material and webhook URLs
/// from any value that may be returned by MCP tools or written to job logs.
class Redactor {
  Redactor({Iterable<String> secrets = const <String>[]})
      : _secrets = _normalizeSecrets(secrets);

  factory Redactor.fromRepository(ProjectRepository repository) {
    final secrets = <String>{};

    void add(String? raw) {
      if (raw == null) return;
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed == '[REDACTED]') return;
      secrets.add(trimmed);
      if (trimmed.contains(r'${')) {
        final resolved = resolveEnvPlaceholders(trimmed);
        if (resolved != trimmed && resolved.trim().isNotEmpty) {
          secrets.add(resolved.trim());
        }
      }
    }

    final settings = repository.loadSettings();
    add(settings.dingTalkSecret);
    add(settings.dingTalkAppSecret);
    add(settings.dingTalkWebhookUrl);

    for (final project in repository.listProjects()) {
      add(project.signing.storePassword);
      add(project.signing.keyPassword);
      add(project.signing.resolvedStorePassword());
      add(project.signing.resolvedKeyPassword());
      for (final entry in project.channels.values) {
        for (final raw in entry.credentials.values) {
          add(raw);
          final resolved = resolveEnvPlaceholders(raw);
          if (resolved != raw) add(resolved);
        }
      }
      final cache = repository.loadRuntimeCache(project.id);
      for (final token in cache.tokens.values) {
        add(token.accessToken);
      }
    }
    return Redactor(secrets: secrets);
  }

  static const String mask = '[REDACTED]';

  final List<String> _secrets;

  static List<String> _normalizeSecrets(Iterable<String> input) {
    final values = input
        .map((e) => e.trim())
        .where((e) => e.length >= 3 && e != mask)
        .toSet()
        .toList();
    values.sort((a, b) => b.length.compareTo(a.length));
    return values;
  }

  static final RegExp _sensitiveKey = RegExp(
    r'(secret|password|passwd|token|private[_-]?key|credential|authorization|api[_-]?key|access[_-]?key|webhook[_-]?url)',
    caseSensitive: false,
  );

  static final RegExp _pemBlock = RegExp(
    r'-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----',
  );

  static final RegExp _bearer = RegExp(
    r'(\bbearer\s+)[A-Za-z0-9._~+/=-]+',
    caseSensitive: false,
  );

  static final RegExp _keyValue = RegExp(
    r'''(\b(?:access_?token|refresh_?token|client_?secret|clientsecret|secret_?key|secretkey|access_?secret|accesssecret|private_?key|privatekey|store_?password|storepassword|key_?password|keypassword|password|webhook_?url|secret)\b["']?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,&;}]+)''',
    caseSensitive: false,
  );

  bool isSensitiveKey(String key) => _sensitiveKey.hasMatch(key);

  String redactText(String input) {
    if (input.isEmpty) return input;
    var output = input.replaceAll(_pemBlock, mask);
    output = output.replaceAllMapped(
      _bearer,
      (m) => '${m.group(1)}$mask',
    );
    output = output.replaceAllMapped(
      _keyValue,
      (m) => '${m.group(1)}$mask',
    );
    for (final secret in _secrets) {
      if (output.contains(secret)) {
        output = output.replaceAll(secret, mask);
      }
    }
    return output;
  }

  Object? sanitize(Object? value) {
    if (value is String) return redactText(value);
    if (value is Map) {
      final result = <String, dynamic>{};
      value.forEach((rawKey, rawValue) {
        final key = rawKey.toString();
        if (isSensitiveKey(key) &&
            rawValue is! bool &&
            rawValue is! num &&
            rawValue != null) {
          result[key] = mask;
        } else {
          result[key] = sanitize(rawValue);
        }
      });
      return result;
    }
    if (value is Iterable) {
      return value.map(sanitize).toList(growable: false);
    }
    return value;
  }

  Map<String, dynamic> sanitizeMap(Map<String, dynamic> input) {
    return sanitize(input)! as Map<String, dynamic>;
  }
}
