enum ReleaseType {
  immediate,
  scheduled,
}

enum ChannelReleaseStatus {
  pending,
  running,
  submitted,
  failed,
  skipped,
  cancelled,
}

/// Metadata for the APK associated with a release.
///
/// [workCopyFile], [secondaryApkFile], and [iconFile] are release-relative paths.
class ApkMetadata {
  const ApkMetadata({
    this.sourcePath = '',
    this.workCopyFile = '',
    this.secondaryApkFile = '',
    this.packageName = '',
    this.label = '',
    this.versionName = '',
    this.versionCode = 0,
    this.abis = const <String>[],
    this.sha256 = '',
    this.fileSize = 0,
    this.iconFile = '',
    this.iconMd5 = '',
  });

  final String sourcePath;
  final String workCopyFile;

  /// Optional secondary ABI APK path (reserved for 32/64-bit dual-APK stores).
  final String secondaryApkFile;
  final String packageName;
  final String label;
  final String versionName;
  final int versionCode;
  final List<String> abis;
  final String sha256;
  final int fileSize;
  final String iconFile;
  final String iconMd5;

  ApkMetadata copyWith({
    String? sourcePath,
    String? workCopyFile,
    String? secondaryApkFile,
    String? packageName,
    String? label,
    String? versionName,
    int? versionCode,
    List<String>? abis,
    String? sha256,
    int? fileSize,
    String? iconFile,
    String? iconMd5,
  }) {
    return ApkMetadata(
      sourcePath: sourcePath ?? this.sourcePath,
      workCopyFile: workCopyFile ?? this.workCopyFile,
      secondaryApkFile: secondaryApkFile ?? this.secondaryApkFile,
      packageName: packageName ?? this.packageName,
      label: label ?? this.label,
      versionName: versionName ?? this.versionName,
      versionCode: versionCode ?? this.versionCode,
      abis: abis ?? this.abis,
      sha256: sha256 ?? this.sha256,
      fileSize: fileSize ?? this.fileSize,
      iconFile: iconFile ?? this.iconFile,
      iconMd5: iconMd5 ?? this.iconMd5,
    );
  }

  factory ApkMetadata.fromJson(Map<String, dynamic> json) {
    final rawAbis = json['abis'];
    return ApkMetadata(
      sourcePath: json['sourcePath']?.toString() ?? '',
      workCopyFile: json['workCopyFile']?.toString() ?? '',
      secondaryApkFile: json['secondaryApkFile']?.toString() ?? '',
      packageName: json['packageName']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      versionName: json['versionName']?.toString() ?? '',
      versionCode: (json['versionCode'] as num?)?.toInt() ?? 0,
      abis: rawAbis is List
          ? rawAbis.map((e) => e.toString()).toList(growable: false)
          : const <String>[],
      sha256: json['sha256']?.toString() ?? '',
      fileSize: (json['fileSize'] as num?)?.toInt() ?? 0,
      iconFile: json['iconFile']?.toString() ?? '',
      iconMd5: json['iconMd5']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'sourcePath': sourcePath,
        'workCopyFile': workCopyFile,
        'secondaryApkFile': secondaryApkFile,
        'packageName': packageName,
        'label': label,
        'versionName': versionName,
        'versionCode': versionCode,
        'abis': abis,
        'sha256': sha256,
        'fileSize': fileSize,
        'iconFile': iconFile,
        'iconMd5': iconMd5,
      };
}

/// Release notes and store visual assets for a specific version.
class ReleaseNotes {
  const ReleaseNotes({
    this.updateDesc = '',
    this.brief = '',
    this.appDesc = '',
    this.screenshots = const <String>[],
    this.iconChanged = false,
  });

  final String updateDesc;
  final String brief;
  final String appDesc;

  /// Release-relative paths (e.g. `screenshots/01.png`).
  final List<String> screenshots;
  final bool iconChanged;

  ReleaseNotes copyWith({
    String? updateDesc,
    String? brief,
    String? appDesc,
    List<String>? screenshots,
    bool? iconChanged,
  }) {
    return ReleaseNotes(
      updateDesc: updateDesc ?? this.updateDesc,
      brief: brief ?? this.brief,
      appDesc: appDesc ?? this.appDesc,
      screenshots: screenshots ?? this.screenshots,
      iconChanged: iconChanged ?? this.iconChanged,
    );
  }

  factory ReleaseNotes.fromJson(Map<String, dynamic> json) {
    final rawShots = json['screenshots'];
    return ReleaseNotes(
      updateDesc: json['updateDesc']?.toString() ?? '',
      brief: json['brief']?.toString() ?? '',
      appDesc: json['appDesc']?.toString() ?? '',
      screenshots: rawShots is List
          ? rawShots.map((e) => e.toString()).toList(growable: false)
          : const <String>[],
      iconChanged: json['iconChanged'] == true,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updateDesc': updateDesc,
        'brief': brief,
        'appDesc': appDesc,
        'screenshots': screenshots,
        'iconChanged': iconChanged,
      };
}

/// Per-channel publish result recorded inside a [ReleaseRecord].
class ChannelReleaseRecord {
  const ChannelReleaseRecord({
    required this.channelId,
    this.status = ChannelReleaseStatus.pending,
    this.channelApkFile = '',
    this.exportedApkPath = '',
    this.attemptCount = 0,
    this.submittedAt,
    this.updatedAt,
    this.errorMessage = '',
    this.remoteReceipt = '',
  });

  final String channelId;
  final ChannelReleaseStatus status;

  /// Release-relative path inside `artifacts/channels/`.
  final String channelApkFile;

  /// Optional external exported path (e.g. for official or package-only mode).
  final String exportedApkPath;
  final int attemptCount;
  final DateTime? submittedAt;
  final DateTime? updatedAt;
  final String errorMessage;
  final String remoteReceipt;

  ChannelReleaseRecord copyWith({
    String? channelId,
    ChannelReleaseStatus? status,
    String? channelApkFile,
    String? exportedApkPath,
    int? attemptCount,
    DateTime? submittedAt,
    DateTime? updatedAt,
    String? errorMessage,
    String? remoteReceipt,
  }) {
    return ChannelReleaseRecord(
      channelId: channelId ?? this.channelId,
      status: status ?? this.status,
      channelApkFile: channelApkFile ?? this.channelApkFile,
      exportedApkPath: exportedApkPath ?? this.exportedApkPath,
      attemptCount: attemptCount ?? this.attemptCount,
      submittedAt: submittedAt ?? this.submittedAt,
      updatedAt: updatedAt ?? this.updatedAt,
      errorMessage: errorMessage ?? this.errorMessage,
      remoteReceipt: remoteReceipt ?? this.remoteReceipt,
    );
  }

  factory ChannelReleaseRecord.fromJson(
    String channelId,
    Map<String, dynamic> json,
  ) {
    final statusName = json['status']?.toString() ?? 'pending';
    final status = ChannelReleaseStatus.values.firstWhere(
      (e) => e.name == statusName,
      orElse: () => ChannelReleaseStatus.pending,
    );
    return ChannelReleaseRecord(
      channelId: json['channelId']?.toString() ?? channelId,
      status: status,
      channelApkFile: json['channelApkFile']?.toString() ?? '',
      exportedApkPath: json['exportedApkPath']?.toString() ?? '',
      attemptCount: (json['attemptCount'] as num?)?.toInt() ?? 0,
      submittedAt: _parseDateTime(json['submittedAt']),
      updatedAt: _parseDateTime(json['updatedAt']),
      errorMessage: json['errorMessage']?.toString() ?? '',
      remoteReceipt: json['remoteReceipt']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'channelId': channelId,
        'status': status.name,
        'channelApkFile': channelApkFile,
        'exportedApkPath': exportedApkPath,
        'attemptCount': attemptCount,
        if (submittedAt != null)
          'submittedAt': submittedAt!.toUtc().toIso8601String(),
        if (updatedAt != null)
          'updatedAt': updatedAt!.toUtc().toIso8601String(),
        'errorMessage': errorMessage,
        'remoteReceipt': remoteReceipt,
      };
}

/// Complete archive for a single version release (`releases/<versionCode>/release.yaml`).
class ReleaseRecord {
  const ReleaseRecord({
    required this.versionCode,
    required this.versionName,
    required this.createdAt,
    required this.updatedAt,
    this.releaseType = ReleaseType.immediate,
    this.apk = const ApkMetadata(),
    this.notes = const ReleaseNotes(),
    this.channelResults = const <String, ChannelReleaseRecord>{},
  });

  final int versionCode;
  final String versionName;
  final DateTime createdAt;
  final DateTime updatedAt;
  final ReleaseType releaseType;
  final ApkMetadata apk;
  final ReleaseNotes notes;
  final Map<String, ChannelReleaseRecord> channelResults;

  List<String> get failedChannelIds => channelResults.entries
      .where((e) => e.value.status == ChannelReleaseStatus.failed)
      .map((e) => e.key)
      .toList(growable: false);

  int get submittedCount => channelResults.values
      .where((e) => e.status == ChannelReleaseStatus.submitted)
      .length;

  int get failedCount => channelResults.values
      .where((e) => e.status == ChannelReleaseStatus.failed)
      .length;

  ReleaseRecord copyWith({
    int? versionCode,
    String? versionName,
    DateTime? createdAt,
    DateTime? updatedAt,
    ReleaseType? releaseType,
    ApkMetadata? apk,
    ReleaseNotes? notes,
    Map<String, ChannelReleaseRecord>? channelResults,
  }) {
    return ReleaseRecord(
      versionCode: versionCode ?? this.versionCode,
      versionName: versionName ?? this.versionName,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      releaseType: releaseType ?? this.releaseType,
      apk: apk ?? this.apk,
      notes: notes ?? this.notes,
      channelResults: channelResults ?? this.channelResults,
    );
  }

  ReleaseRecord withChannelResult(ChannelReleaseRecord record) {
    final next = Map<String, ChannelReleaseRecord>.from(channelResults);
    next[record.channelId] = record;
    return copyWith(
      updatedAt: DateTime.now().toUtc(),
      channelResults: Map<String, ChannelReleaseRecord>.unmodifiable(next),
    );
  }

  factory ReleaseRecord.fromJson(Map<String, dynamic> json) {
    final rawResults = json['channelResults'];
    final results = <String, ChannelReleaseRecord>{};
    if (rawResults is Map) {
      rawResults.forEach((key, value) {
        if (value is Map) {
          results[key.toString()] = ChannelReleaseRecord.fromJson(
            key.toString(),
            Map<String, dynamic>.from(value),
          );
        }
      });
    }
    final releaseTypeName = json['releaseType']?.toString() ?? 'immediate';
    final releaseType = ReleaseType.values.firstWhere(
      (e) => e.name == releaseTypeName,
      orElse: () => ReleaseType.immediate,
    );
    final rawApk = json['apk'];
    final rawNotes = json['notes'];
    final now = DateTime.now().toUtc();
    return ReleaseRecord(
      versionCode: (json['versionCode'] as num?)?.toInt() ?? 0,
      versionName: json['versionName']?.toString() ?? '',
      createdAt: _parseDateTime(json['createdAt']) ?? now,
      updatedAt: _parseDateTime(json['updatedAt']) ?? now,
      releaseType: releaseType,
      apk: rawApk is Map
          ? ApkMetadata.fromJson(Map<String, dynamic>.from(rawApk))
          : const ApkMetadata(),
      notes: rawNotes is Map
          ? ReleaseNotes.fromJson(Map<String, dynamic>.from(rawNotes))
          : const ReleaseNotes(),
      channelResults: Map<String, ChannelReleaseRecord>.unmodifiable(results),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'versionCode': versionCode,
        'versionName': versionName,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'releaseType': releaseType.name,
        'apk': apk.toJson(),
        'notes': notes.toJson(),
        'channelResults':
            channelResults.map((k, v) => MapEntry(k, v.toJson())),
      };
}

DateTime? _parseDateTime(Object? raw) {
  if (raw == null) return null;
  if (raw is DateTime) return raw;
  return DateTime.tryParse(raw.toString());
}
