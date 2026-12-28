import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../config/app_config.dart';
import '../models/screen_share_models.dart';
import 'native_screen_share_service.dart';

/// Bridges trusted WebView JavaScript calls to [NativeScreenShareService]
/// and dispatches asynchronous native lifecycle events back to `window.AlreemsNative`.
class WebViewBridgeService {
  WebViewBridgeService({
    required this.webViewController,
    required this.screenShareService,
  });

  final WebViewController webViewController;
  final NativeScreenShareService screenShareService;

  StreamSubscription<ScreenShareEvent>? _eventSubscription;
  bool _disposed = false;

  /// JavaScript shim injected on every trusted page load.
  static const String injectionScript = r'''
(function () {
  if (window.AlreemsNative && window.AlreemsNative.__initialized) {
    return;
  }

  const pending = new Map();
  const listeners = new Set();
  let seq = 0;

  function sendCommand(command, payload) {
    return new Promise((resolve, reject) => {
      if (!window.AlreemsBridge || typeof window.AlreemsBridge.postMessage !== 'function') {
        reject(new Error('Native bridge unavailable'));
        return;
      }
      const requestId = 'req_' + (++seq) + '_' + Date.now();
      const timeout = setTimeout(() => {
        if (pending.has(requestId)) {
          pending.delete(requestId);
          reject(new Error('Native bridge request timed out'));
        }
      }, 30000);

      pending.set(requestId, { resolve, reject, timeout });
      try {
        window.AlreemsBridge.postMessage(JSON.stringify({
          requestId,
          command,
          payload: payload || {}
        }));
      } catch (err) {
        clearTimeout(timeout);
        pending.delete(requestId);
        reject(err);
      }
    });
  }

  window.AlreemsNative = {
    __initialized: true,
    isAvailable: true,
    platform: 'android',
    supportsNativeScreenShare: true,

    startScreenShare: function (config) {
      return sendCommand('startNativeScreenShare', config);
    },

    stopScreenShare: function () {
      return sendCommand('stopNativeScreenShare', {});
    },

    getScreenShareStatus: function () {
      return sendCommand('getNativeScreenShareStatus', {});
    },

    getPlatformInfo: function () {
      return sendCommand('getPlatformInfo', {});
    },

    onEvent: function (callback) {
      if (typeof callback !== 'function') return function () {};
      listeners.add(callback);
      return function () { listeners.delete(callback); };
    },

    __resolveResponse: function (message) {
      const entry = pending.get(message.requestId);
      if (!entry) return;
      clearTimeout(entry.timeout);
      pending.delete(message.requestId);
      if (message.ok) {
        entry.resolve(message.data);
      } else {
        entry.reject(new Error(message.error || 'Native command failed'));
      }
    },

    __dispatchEvent: function (eventPayload) {
      listeners.forEach((cb) => {
        try {
          cb(eventPayload);
        } catch (err) {
          console.error('AlreemsNative listener error:', err);
        }
      });
      try {
        window.dispatchEvent(new CustomEvent('alreems:screen-share', { detail: eventPayload }));
      } catch (err) {
        // Ignore CustomEvent issues
      }
    }
  };

  try {
    window.dispatchEvent(new Event('alreems:native-ready'));
  } catch (err) {
    // Ignore event dispatch issues
  }
})();
''';

  /// Subscribes to native screen-share events and forwards them to the WebView.
  void startListening() {
    _eventSubscription?.cancel();
    _eventSubscription = screenShareService.events.listen(
      (event) {
        if (_disposed) return;
        _dispatchEventToJs(event);
      },
      onError: (Object err) {
        if (kDebugMode) {
          debugPrint('NativeScreenShareService event stream error: $err');
        }
      },
    );
  }

  /// Injects `window.AlreemsNative` if the current WebView URL is a trusted origin.
  Future<void> injectIfTrusted(String? url) async {
    final uri = url == null ? null : Uri.tryParse(url);
    if (!AppConfig.isTrustedOrigin(uri)) return;
    try {
      await webViewController.runJavaScript(injectionScript);
    } catch (err) {
      if (kDebugMode) {
        debugPrint('Failed to inject AlreemsNative bridge: $err');
      }
    }
  }

  /// Handles incoming messages from the WebView `AlreemsBridge` JavaScriptChannel.
  Future<void> handleJavaScriptMessage(JavaScriptMessage message) async {
    final currentUrl = await webViewController.currentUrl();
    final currentUri = currentUrl == null ? null : Uri.tryParse(currentUrl);
    if (!AppConfig.isTrustedOrigin(currentUri)) {
      if (kDebugMode) {
        debugPrint('Blocked bridge message from untrusted origin.');
      }
      return;
    }

    Map<String, dynamic> envelope;
    try {
      final decoded = jsonDecode(message.message);
      if (decoded is! Map<String, dynamic>) return;
      envelope = decoded;
    } catch (_) {
      return;
    }

    final requestId = envelope['requestId']?.toString() ?? '';
    final command = envelope['command']?.toString() ?? '';
    final payload = envelope['payload'] is Map<String, dynamic>
        ? envelope['payload'] as Map<String, dynamic>
        : <String, dynamic>{};

    if (requestId.isEmpty || command.isEmpty) return;

    try {
      switch (command) {
        case 'getPlatformInfo':
          await _respond(requestId, ok: true, data: {
            'platform': 'android',
            'wrapper': 'flutter',
            'supportsNativeScreenShare': true,
            'appName': AppConfig.appName,
            'packageId': AppConfig.packageId,
          });
          break;

        case 'getNativeScreenShareStatus':
          final status = await screenShareService.getScreenShareStatus();
          await _respond(requestId, ok: true, data: status.toJson());
          break;

        case 'startNativeScreenShare':
          final req = ScreenShareStartRequest.fromJson(payload);
          if (req == null) {
            await _respond(
              requestId,
              ok: false,
              error: 'Invalid screen-share request: appId, channelName, and positive uid are required.',
            );
            return;
          }
          final status = await screenShareService.startScreenShare(req);
          await _respond(
            requestId,
            ok: status.state != 'failed',
            data: status.toJson(),
            error: status.state == 'failed' ? status.message : null,
          );
          break;

        case 'stopNativeScreenShare':
          final status = await screenShareService.stopScreenShare();
          await _respond(
            requestId,
            ok: status.state != 'failed',
            data: status.toJson(),
            error: status.state == 'failed' ? status.message : null,
          );
          break;

        default:
          await _respond(requestId, ok: false, error: 'Unsupported command: $command');
      }
    } catch (err) {
      await _respond(requestId, ok: false, error: err.toString());
    }
  }

  Future<void> _respond(
    String requestId, {
    required bool ok,
    Map<String, dynamic>? data,
    String? error,
  }) async {
    if (_disposed) return;
    final payload = jsonEncode({
      'requestId': requestId,
      'ok': ok,
      if (data != null) 'data': data,
      if (error != null) 'error': error,
    });
    try {
      await webViewController.runJavaScript(
        'if (window.AlreemsNative && window.AlreemsNative.__resolveResponse) { window.AlreemsNative.__resolveResponse($payload); }',
      );
    } catch (err) {
      if (kDebugMode) {
        debugPrint('Failed to send bridge response: $err');
      }
    }
  }

  Future<void> _dispatchEventToJs(ScreenShareEvent event) async {
    final currentUrl = await webViewController.currentUrl();
    if (!AppConfig.isTrustedOrigin(currentUrl == null ? null : Uri.tryParse(currentUrl))) {
      return;
    }
    final payload = jsonEncode(event.toJson());
    try {
      await webViewController.runJavaScript(
        'if (window.AlreemsNative && window.AlreemsNative.__dispatchEvent) { window.AlreemsNative.__dispatchEvent($payload); }',
      );
    } catch (err) {
      if (kDebugMode) {
        debugPrint('Failed to dispatch native event to JS: $err');
      }
    }
  }

  void dispose() {
    _disposed = true;
    _eventSubscription?.cancel();
    _eventSubscription = null;
  }
}
