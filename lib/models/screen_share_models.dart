/// Typed request/response/event models for native screen sharing.
class ScreenShareStartRequest {
  const ScreenShareStartRequest({
    required this.appId,
    required this.channelName,
    required this.uid,
    this.token,
  });

  final String appId;
  final String channelName;
  final int uid;
  final String? token;

  Map<String, dynamic> toMap() => {
        'appId': appId,
        'channelName': channelName,
        'uid': uid,
        'token': token ?? '',
      };

  static ScreenShareStartRequest? fromJson(Map<String, dynamic> map) {
    final appId = (map['appId'] ?? '').toString().trim();
    final channelName = (map['channelName'] ?? '').toString().trim();
    final rawUid = map['uid'];
    final uid = rawUid is int ? rawUid : int.tryParse(rawUid?.toString() ?? '');
    final rawToken = map['token'];
    final token = rawToken == null ? null : rawToken.toString();

    if (appId.isEmpty || channelName.isEmpty || uid == null || uid <= 0) {
      return null;
    }

    return ScreenShareStartRequest(
      appId: appId,
      channelName: channelName,
      uid: uid,
      token: token,
    );
  }
}

class ScreenShareStatus {
  const ScreenShareStatus({
    required this.state,
    this.channelName,
    this.uid,
    this.message,
  });

  /// One of: idle, permission_required, starting, active, stopping, failed, disconnected
  final String state;
  final String? channelName;
  final int? uid;
  final String? message;

  bool get isActive => state == 'active';

  factory ScreenShareStatus.fromMap(Map<dynamic, dynamic> map) {
    return ScreenShareStatus(
      state: (map['state'] ?? 'idle').toString(),
      channelName: map['channelName']?.toString(),
      uid: map['uid'] is int ? map['uid'] as int : int.tryParse('${map['uid']}'),
      message: map['message']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'state': state,
        'active': isActive,
        if (channelName != null) 'channelName': channelName,
        if (uid != null) 'uid': uid,
        if (message != null) 'message': message,
      };
}

class ScreenShareEvent {
  const ScreenShareEvent({
    required this.event,
    required this.status,
    this.code,
    this.message,
  });

  /// One of:
  /// - screenSharePermissionRequired
  /// - screenShareStarted
  /// - screenShareStopped
  /// - screenShareFailed
  /// - screenShareDisconnected
  final String event;
  final ScreenShareStatus status;
  final String? code;
  final String? message;

  factory ScreenShareEvent.fromMap(Map<dynamic, dynamic> map) {
    return ScreenShareEvent(
      event: (map['event'] ?? '').toString(),
      status: ScreenShareStatus.fromMap(map),
      code: map['code']?.toString(),
      message: map['message']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'event': event,
        ...status.toJson(),
        if (code != null) 'code': code,
        if (message != null) 'message': message,
      };
}
