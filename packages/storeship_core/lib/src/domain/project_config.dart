import 'dart:io';

import 'package:uuid/uuid.dart';

const int kCurrentProjectSchemaVersion = 1;

/// Resolves `${ENV_VAR}` placeholders in a string using [environment]
/// (defaults to [Platform.environment]).
String resolveEnvPlaceholders(
  String raw, {
  Map<String, String>? environment,
}) {
  if (!raw.contains(r'${')) return raw;
  final env = environment ?? Platform.environment;
  return raw.replaceAllMapped(RegExp(r'\$\{([A-Za-z_][A-Za-z0-9_]*)\}'), (m) {
    final key = m.group(1)!;
    return env[key] ?? m.group(0)!;
  });
}

/// Global StoreShip application settings stored in `<dataDir>/settings.yaml`.
class AppSettings {
  const AppSettings({
    this.schemaVersion = 1,
    this.toolsDir = '',
    this.javaPath = '',
    this.defaultConcurrency = 1,
    this.outputNamingTemplate = '{name}_{versionName}_{versionCode}_{channel}.apk',
    this.statusPollMinutes = 60,
    this.notifyOnAllChanges = false,
    this.dingTalkMode = 'webhook',
    this.dingTalkWebhookUrl = '',
    this.dingTalkSecret = '',
    this.dingTalkAppKey = '',
    this.dingTalkAppSecret = '',
    this.dingTalkRobotCode = '',
    this.dingTalkTemplateId = '',
    this.dingTalkOpenConversationId = '',
  });

  final int schemaVersion;
  final String toolsDir;
  final String javaPath;
  final int defaultConcurrency;
  final String outputNamingTemplate;

  /// Background status polling interval in minutes for auditing channels.
  /// `0` disables background polling; `60` polls auditing channels hourly
  /// (non-auditing channels are checked once every 24 hours).
  final int statusPollMinutes;

  /// When `false` (default), notifications are only sent for major milestones
  /// (all channels approved, or any channel rejected/off-shelf).
  /// When `true`, individual channel approvals also trigger notifications.
  final bool notifyOnAllChanges;

  /// DingTalk notification delivery mode: `'webhook'` or `'card'`.
  final String dingTalkMode;

  /// Optional DingTalk custom robot Webhook URL.
  final String dingTalkWebhookUrl;

  /// Optional DingTalk custom robot signing secret (HMAC-SHA256).
  final String dingTalkSecret;

  /// DingTalk internal app credentials & target for Interactive Cards.
  final String dingTalkAppKey;
  final String dingTalkAppSecret;
  final String dingTalkRobotCode;
  final String dingTalkTemplateId;
  final String dingTalkOpenConversationId;

  AppSettings copyWith({
    int? schemaVersion,
    String? toolsDir,
    String? javaPath,
    int? defaultConcurrency,
    String? outputNamingTemplate,
    int? statusPollMinutes,
    bool? notifyOnAllChanges,
    String? dingTalkMode,
    String? dingTalkWebhookUrl,
    String? dingTalkSecret,
    String? dingTalkAppKey,
    String? dingTalkAppSecret,
    String? dingTalkRobotCode,
    String? dingTalkTemplateId,
    String? dingTalkOpenConversationId,
  }) {
    return AppSettings(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      toolsDir: toolsDir ?? this.toolsDir,
      javaPath: javaPath ?? this.javaPath,
      defaultConcurrency: defaultConcurrency ?? this.defaultConcurrency,
      outputNamingTemplate: outputNamingTemplate ?? this.outputNamingTemplate,
      statusPollMinutes: statusPollMinutes ?? this.statusPollMinutes,
      notifyOnAllChanges: notifyOnAllChanges ?? this.notifyOnAllChanges,
      dingTalkMode: dingTalkMode ?? this.dingTalkMode,
      dingTalkWebhookUrl: dingTalkWebhookUrl ?? this.dingTalkWebhookUrl,
      dingTalkSecret: dingTalkSecret ?? this.dingTalkSecret,
      dingTalkAppKey: dingTalkAppKey ?? this.dingTalkAppKey,
      dingTalkAppSecret: dingTalkAppSecret ?? this.dingTalkAppSecret,
      dingTalkRobotCode: dingTalkRobotCode ?? this.dingTalkRobotCode,
      dingTalkTemplateId: dingTalkTemplateId ?? this.dingTalkTemplateId,
      dingTalkOpenConversationId:
          dingTalkOpenConversationId ?? this.dingTalkOpenConversationId,
    );
  }

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawPoll = (json['statusPollMinutes'] as num?)?.toInt();
    // Migrate legacy 30m default to 60m while preserving explicit 0 (disabled).
    final normalizedPoll = rawPoll == null ? 60 : (rawPoll <= 0 ? 0 : 60);
    final rawMode = json['dingTalkMode']?.toString() ?? 'webhook';
    return AppSettings(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
      toolsDir: json['toolsDir']?.toString() ?? '',
      javaPath: json['javaPath']?.toString() ?? '',
      defaultConcurrency: (json['defaultConcurrency'] as num?)?.toInt() ?? 1,
      outputNamingTemplate: json['outputNamingTemplate']?.toString() ??
          '{name}_{versionName}_{versionCode}_{channel}.apk',
      statusPollMinutes: normalizedPoll,
      notifyOnAllChanges: json['notifyOnAllChanges'] == true,
      dingTalkMode: rawMode == 'card' ? 'card' : 'webhook',
      dingTalkWebhookUrl: json['dingTalkWebhookUrl']?.toString() ?? '',
      dingTalkSecret: json['dingTalkSecret']?.toString() ?? '',
      dingTalkAppKey: json['dingTalkAppKey']?.toString() ?? '',
      dingTalkAppSecret: json['dingTalkAppSecret']?.toString() ?? '',
      dingTalkRobotCode: json['dingTalkRobotCode']?.toString() ?? '',
      dingTalkTemplateId: json['dingTalkTemplateId']?.toString() ?? '',
      dingTalkOpenConversationId:
          json['dingTalkOpenConversationId']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schemaVersion': schemaVersion,
        'toolsDir': toolsDir,
        'javaPath': javaPath,
        'defaultConcurrency': defaultConcurrency,
        'outputNamingTemplate': outputNamingTemplate,
        'statusPollMinutes': statusPollMinutes,
        'notifyOnAllChanges': notifyOnAllChanges,
        'dingTalkMode': dingTalkMode,
        'dingTalkWebhookUrl': dingTalkWebhookUrl,
        'dingTalkSecret': dingTalkSecret,
        'dingTalkAppKey': dingTalkAppKey,
        'dingTalkAppSecret': dingTalkAppSecret,
        'dingTalkRobotCode': dingTalkRobotCode,
        'dingTalkTemplateId': dingTalkTemplateId,
        'dingTalkOpenConversationId': dingTalkOpenConversationId,
      };
}

/// Android APK signing configuration.
///
/// [keystoreFile] is stored as a project-relative path (e.g. `assets/release.jks`).
/// [storePassword] and [keyPassword] support `${ENV_VAR}` placeholders for CI/CD.
class SigningConfig {
  const SigningConfig({
    this.keystoreFile = '',
    this.keyAlias = '',
    this.storePassword = '',
    this.keyPassword = '',
  });

  final String keystoreFile;
  final String keyAlias;
  final String storePassword;
  final String keyPassword;

  bool get isComplete =>
      keystoreFile.isNotEmpty &&
      keyAlias.isNotEmpty &&
      storePassword.isNotEmpty &&
      keyPassword.isNotEmpty;

  String resolvedStorePassword([Map<String, String>? env]) =>
      resolveEnvPlaceholders(storePassword, environment: env);

  String resolvedKeyPassword([Map<String, String>? env]) =>
      resolveEnvPlaceholders(keyPassword, environment: env);

  SigningConfig sanitized() => SigningConfig(
        keystoreFile: '',
        keyAlias: keyAlias,
        storePassword: '',
        keyPassword: '',
      );

  SigningConfig copyWith({
    String? keystoreFile,
    String? keyAlias,
    String? storePassword,
    String? keyPassword,
  }) {
    return SigningConfig(
      keystoreFile: keystoreFile ?? this.keystoreFile,
      keyAlias: keyAlias ?? this.keyAlias,
      storePassword: storePassword ?? this.storePassword,
      keyPassword: keyPassword ?? this.keyPassword,
    );
  }

  factory SigningConfig.fromJson(Map<String, dynamic> json) {
    return SigningConfig(
      keystoreFile: json['keystoreFile']?.toString() ?? '',
      keyAlias: json['keyAlias']?.toString() ?? '',
      storePassword: json['storePassword']?.toString() ?? '',
      keyPassword: json['keyPassword']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'keystoreFile': keystoreFile,
        'keyAlias': keyAlias,
        'storePassword': storePassword,
        'keyPassword': keyPassword,
      };
}

/// Static configuration for a single market channel.
///
/// Never stores runtime tokens, query status, or temporary file paths.
class ChannelEntry {
  const ChannelEntry({
    this.enabled = false,
    this.credentials = const <String, String>{},
  });

  final bool enabled;
  final Map<String, String> credentials;

  String value(String key, {Map<String, String>? env}) {
    final raw = credentials[key] ?? '';
    return resolveEnvPlaceholders(raw, environment: env);
  }

  ChannelEntry copyWith({
    bool? enabled,
    Map<String, String>? credentials,
  }) {
    return ChannelEntry(
      enabled: enabled ?? this.enabled,
      credentials: credentials ?? Map<String, String>.from(this.credentials),
    );
  }

  factory ChannelEntry.fromJson(Map<String, dynamic> json) {
    final rawCreds = json['credentials'];
    final creds = <String, String>{};
    if (rawCreds is Map) {
      rawCreds.forEach((key, value) {
        if (value != null) {
          creds[key.toString()] = value.toString();
        }
      });
    }
    return ChannelEntry(
      enabled: json['enabled'] == true,
      credentials: Map<String, String>.unmodifiable(creds),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'credentials': Map<String, String>.from(credentials),
      };
}

/// Validates an Android applicationId / package name (e.g. `com.example.app`).
bool isValidAndroidPackageName(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return false;
  return RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$')
      .hasMatch(trimmed);
}

/// Static project configuration persisted in `projects/<id>/project.yaml`.
class ProjectConfig {
  const ProjectConfig({
    this.schemaVersion = kCurrentProjectSchemaVersion,
    required this.id,
    this.name = '',
    this.packageName = '',
    this.avatarFile = '',
    this.defaultOutputDir = '',
    this.signing = const SigningConfig(),
    this.channels = const <String, ChannelEntry>{},
  });

  factory ProjectConfig.create({
    required String name,
    required String packageName,
  }) {
    final trimmedName = name.trim();
    final trimmedPkg = packageName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(name, 'name', '项目名称不能为空');
    }
    if (!isValidAndroidPackageName(trimmedPkg)) {
      throw ArgumentError.value(
        packageName,
        'packageName',
        'Android 包名格式不正确（示例：com.example.app）',
      );
    }
    return ProjectConfig(
      id: const Uuid().v4(),
      name: trimmedName,
      packageName: trimmedPkg,
    );
  }

  final int schemaVersion;
  final String id;
  final String name;
  final String packageName;
  final String avatarFile;
  final String defaultOutputDir;
  final SigningConfig signing;
  final Map<String, ChannelEntry> channels;

  ChannelEntry channelFor(String channelId) =>
      channels[channelId] ?? const ChannelEntry();

  List<String> get enabledChannelIds => channels.entries
      .where((e) => e.value.enabled)
      .map((e) => e.key)
      .toList(growable: false);

  ProjectConfig copyWith({
    int? schemaVersion,
    String? id,
    String? name,
    String? packageName,
    String? avatarFile,
    String? defaultOutputDir,
    SigningConfig? signing,
    Map<String, ChannelEntry>? channels,
  }) {
    return ProjectConfig(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      id: id ?? this.id,
      name: name ?? this.name,
      packageName: packageName ?? this.packageName,
      avatarFile: avatarFile ?? this.avatarFile,
      defaultOutputDir: defaultOutputDir ?? this.defaultOutputDir,
      signing: signing ?? this.signing,
      channels: channels ?? this.channels,
    );
  }

  ProjectConfig withChannel(String channelId, ChannelEntry entry) {
    final next = Map<String, ChannelEntry>.from(channels);
    next[channelId] = entry;
    return copyWith(channels: Map<String, ChannelEntry>.unmodifiable(next));
  }

  factory ProjectConfig.fromJson(Map<String, dynamic> json) {
    final rawChannels = json['channels'];
    final channels = <String, ChannelEntry>{};
    if (rawChannels is Map) {
      rawChannels.forEach((key, value) {
        if (value is Map) {
          channels[key.toString()] =
              ChannelEntry.fromJson(Map<String, dynamic>.from(value));
        }
      });
    }
    final rawSigning = json['signing'];
    return ProjectConfig(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ??
          kCurrentProjectSchemaVersion,
      id: json['id']?.toString() ?? const Uuid().v4(),
      name: json['name']?.toString() ?? '',
      packageName: json['packageName']?.toString() ?? '',
      avatarFile: json['avatarFile']?.toString() ?? '',
      defaultOutputDir: json['defaultOutputDir']?.toString() ?? '',
      signing: rawSigning is Map
          ? SigningConfig.fromJson(Map<String, dynamic>.from(rawSigning))
          : const SigningConfig(),
      channels: Map<String, ChannelEntry>.unmodifiable(channels),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schemaVersion': schemaVersion,
        'id': id,
        'name': name,
        'packageName': packageName,
        'avatarFile': avatarFile,
        'defaultOutputDir': defaultOutputDir,
        'signing': signing.toJson(),
        'channels': channels.map((k, v) => MapEntry(k, v.toJson())),
      };
}
