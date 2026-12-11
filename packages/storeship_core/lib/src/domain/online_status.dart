enum QueryState {
  idle,
  querying,
  success,
  failed,
}

enum AuditStatus {
  unknown,
  auditing,
  approved,
  rejected,
  offShelf,
}

/// Snapshot of a channel's live status on its app store.
class OnlineStatusSnapshot {
  const OnlineStatusSnapshot({
    required this.channelId,
    this.queryState = QueryState.idle,
    this.auditStatus = AuditStatus.unknown,
    this.versionCode = 0,
    this.versionName = '',
    this.onShelfVersionCode = 0,
    this.onShelfVersionName = '',
    this.updateTime = '',
    this.message = '',
    this.errorMessage = '',
    this.queriedAtMs = 0,
    this.rawResponse,
  });

  final String channelId;
  final QueryState queryState;
  final AuditStatus auditStatus;
  final int versionCode;
  final String versionName;
  final int onShelfVersionCode;
  final String onShelfVersionName;
  final String updateTime;
  final String message;
  final String errorMessage;
  final int queriedAtMs;

  /// Optional raw API response payload captured for diagnostics (not saved to
  /// `runtime_cache.json`, appended to `status_raw.jsonl` when present).
  final Map<String, dynamic>? rawResponse;

  bool isFresh({Duration ttl = const Duration(minutes: 5)}) {
    if (queryState != QueryState.success || queriedAtMs <= 0) return false;
    final ageMs = DateTime.now().millisecondsSinceEpoch - queriedAtMs;
    return ageMs >= 0 && ageMs < ttl.inMilliseconds;
  }

  OnlineStatusSnapshot copyWith({
    String? channelId,
    QueryState? queryState,
    AuditStatus? auditStatus,
    int? versionCode,
    String? versionName,
    int? onShelfVersionCode,
    String? onShelfVersionName,
    String? updateTime,
    String? message,
    String? errorMessage,
    int? queriedAtMs,
    Map<String, dynamic>? rawResponse,
  }) {
    return OnlineStatusSnapshot(
      channelId: channelId ?? this.channelId,
      queryState: queryState ?? this.queryState,
      auditStatus: auditStatus ?? this.auditStatus,
      versionCode: versionCode ?? this.versionCode,
      versionName: versionName ?? this.versionName,
      onShelfVersionCode: onShelfVersionCode ?? this.onShelfVersionCode,
      onShelfVersionName: onShelfVersionName ?? this.onShelfVersionName,
      updateTime: updateTime ?? this.updateTime,
      message: message ?? this.message,
      errorMessage: errorMessage ?? this.errorMessage,
      queriedAtMs: queriedAtMs ?? this.queriedAtMs,
      rawResponse: rawResponse ?? this.rawResponse,
    );
  }

  factory OnlineStatusSnapshot.fromJson(
    String channelId,
    Map<String, dynamic> json,
  ) {
    final qsName = json['queryState']?.toString() ?? 'idle';
    final asName = json['auditStatus']?.toString() ?? 'unknown';
    return OnlineStatusSnapshot(
      channelId: json['channelId']?.toString() ?? channelId,
      queryState: QueryState.values.firstWhere(
        (e) => e.name == qsName,
        orElse: () => QueryState.idle,
      ),
      auditStatus: AuditStatus.values.firstWhere(
        (e) => e.name == asName,
        orElse: () => AuditStatus.unknown,
      ),
      versionCode: (json['versionCode'] as num?)?.toInt() ?? 0,
      versionName: json['versionName']?.toString() ?? '',
      onShelfVersionCode: (json['onShelfVersionCode'] as num?)?.toInt() ?? 0,
      onShelfVersionName: json['onShelfVersionName']?.toString() ?? '',
      updateTime: json['updateTime']?.toString() ?? '',
      message: json['message']?.toString() ?? '',
      errorMessage: json['errorMessage']?.toString() ?? '',
      queriedAtMs: (json['queriedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'channelId': channelId,
        'queryState': queryState.name,
        'auditStatus': auditStatus.name,
        'versionCode': versionCode,
        'versionName': versionName,
        'onShelfVersionCode': onShelfVersionCode,
        'onShelfVersionName': onShelfVersionName,
        'updateTime': updateTime,
        'message': message,
        'errorMessage': errorMessage,
        'queriedAtMs': queriedAtMs,
      };
}

/// Cached OAuth access token for a channel (never exported with project config).
class ChannelTokenCache {
  const ChannelTokenCache({
    required this.accessToken,
    required this.expireAtMs,
  });

  final String accessToken;
  final int expireAtMs;

  bool isValid({Duration safetyMargin = const Duration(seconds: 60)}) {
    if (accessToken.isEmpty || expireAtMs <= 0) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    return (expireAtMs - now) > safetyMargin.inMilliseconds;
  }

  factory ChannelTokenCache.fromJson(Map<String, dynamic> json) {
    return ChannelTokenCache(
      accessToken: json['accessToken']?.toString() ?? '',
      expireAtMs: (json['expireAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'accessToken': accessToken,
        'expireAtMs': expireAtMs,
      };
}

/// Ephemeral runtime cache stored in `projects/<id>/runtime_cache.json`.
class RuntimeCache {
  const RuntimeCache({
    this.tokens = const <String, ChannelTokenCache>{},
    this.onlineStatuses = const <String, OnlineStatusSnapshot>{},
    this.cardTrackIds = const <String, int>{},
  });

  final Map<String, ChannelTokenCache> tokens;
  final Map<String, OnlineStatusSnapshot> onlineStatuses;

  /// Tracks created DingTalk interactive card `outTrackId` -> createdAtMs so
  /// subsequent status updates edit the existing card in place.
  final Map<String, int> cardTrackIds;

  RuntimeCache withToken(String channelId, ChannelTokenCache token) {
    final next = Map<String, ChannelTokenCache>.from(tokens);
    next[channelId] = token;
    return RuntimeCache(
      tokens: Map<String, ChannelTokenCache>.unmodifiable(next),
      onlineStatuses: onlineStatuses,
      cardTrackIds: cardTrackIds,
    );
  }

  RuntimeCache withOnlineStatus(OnlineStatusSnapshot snapshot) {
    final next = Map<String, OnlineStatusSnapshot>.from(onlineStatuses);
    next[snapshot.channelId] = snapshot;
    return RuntimeCache(
      tokens: tokens,
      onlineStatuses: Map<String, OnlineStatusSnapshot>.unmodifiable(next),
      cardTrackIds: cardTrackIds,
    );
  }

  RuntimeCache withCardTrackId(String outTrackId, int createdAtMs) {
    final next = Map<String, int>.from(cardTrackIds);
    next[outTrackId] = createdAtMs;
    return RuntimeCache(
      tokens: tokens,
      onlineStatuses: onlineStatuses,
      cardTrackIds: Map<String, int>.unmodifiable(next),
    );
  }

  factory RuntimeCache.fromJson(Map<String, dynamic> json) {
    final tokens = <String, ChannelTokenCache>{};
    final rawTokens = json['tokens'];
    if (rawTokens is Map) {
      rawTokens.forEach((k, v) {
        if (v is Map) {
          tokens[k.toString()] =
              ChannelTokenCache.fromJson(Map<String, dynamic>.from(v));
        }
      });
    }
    final statuses = <String, OnlineStatusSnapshot>{};
    final rawStatuses = json['onlineStatuses'];
    if (rawStatuses is Map) {
      rawStatuses.forEach((k, v) {
        if (v is Map) {
          statuses[k.toString()] = OnlineStatusSnapshot.fromJson(
            k.toString(),
            Map<String, dynamic>.from(v),
          );
        }
      });
    }
    final tracks = <String, int>{};
    final rawTracks = json['cardTrackIds'];
    if (rawTracks is Map) {
      rawTracks.forEach((k, v) {
        final ms = (v as num?)?.toInt() ?? 0;
        if (ms > 0) tracks[k.toString()] = ms;
      });
    }
    return RuntimeCache(
      tokens: Map<String, ChannelTokenCache>.unmodifiable(tokens),
      onlineStatuses: Map<String, OnlineStatusSnapshot>.unmodifiable(statuses),
      cardTrackIds: Map<String, int>.unmodifiable(tracks),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tokens': tokens.map((k, v) => MapEntry(k, v.toJson())),
        'onlineStatuses':
            onlineStatuses.map((k, v) => MapEntry(k, v.toJson())),
        'cardTrackIds': Map<String, int>.from(cardTrackIds),
      };
}
