import 'dart:async';

import 'package:flutter/services.dart';

import '../config/app_config.dart';
import '../models/screen_share_models.dart';

/// Communicates with the native Kotlin Agora + MediaProjection module.
class NativeScreenShareService {
  NativeScreenShareService();

  static const MethodChannel _methodChannel =
      MethodChannel(AppConfig.methodChannelName);
  static const EventChannel _eventChannel =
      EventChannel(AppConfig.eventChannelName);

  Stream<ScreenShareEvent>? _eventStream;

  /// Stream of native screen-sharing lifecycle events from Kotlin.
  Stream<ScreenShareEvent> get events {
    _eventStream ??= _eventChannel.receiveBroadcastStream().map((raw) {
      if (raw is Map) {
        return ScreenShareEvent.fromMap(raw);
      }
      return const ScreenShareEvent(
        event: 'screenShareFailed',
        status: ScreenShareStatus(state: 'failed'),
        message: 'Malformed native screen-share event',
      );
    });
    return _eventStream!;
  }

  /// Requests MediaProjection permission and starts native Agora screen share.
  Future<ScreenShareStatus> startScreenShare(
    ScreenShareStartRequest request,
  ) async {
    try {
      final result = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'startScreenShare',
        request.toMap(),
      );
      if (result != null) {
        return ScreenShareStatus.fromMap(result);
      }
      return const ScreenShareStatus(state: 'permission_required');
    } on PlatformException catch (e) {
      return ScreenShareStatus(
        state: 'failed',
        message: e.message ?? 'Failed to start native screen sharing',
      );
    }
  }

  /// Stops active native screen share and tears down the foreground service.
  Future<ScreenShareStatus> stopScreenShare() async {
    try {
      final result = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'stopScreenShare',
      );
      if (result != null) {
        return ScreenShareStatus.fromMap(result);
      }
      return const ScreenShareStatus(state: 'idle');
    } on PlatformException catch (e) {
      return ScreenShareStatus(
        state: 'failed',
        message: e.message ?? 'Failed to stop native screen sharing',
      );
    }
  }

  /// Queries current native screen-share status.
  Future<ScreenShareStatus> getScreenShareStatus() async {
    try {
      final result = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'getScreenShareStatus',
      );
      if (result != null) {
        return ScreenShareStatus.fromMap(result);
      }
      return const ScreenShareStatus(state: 'idle');
    } on PlatformException catch (e) {
      return ScreenShareStatus(
        state: 'failed',
        message: e.message ?? 'Unable to query screen-share status',
      );
    }
  }
}
