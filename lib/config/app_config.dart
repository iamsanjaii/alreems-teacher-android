/// Environment and security configuration for Alreems Teacher Android.
class AppConfig {
  AppConfig._();

  static const String appName = 'Alreems Teacher';
  static const String packageId = 'com.alreems.teacher';

  /// Default production URL for the Teacher Portal.
  /// Can be overridden at build time via:
  ///   flutter build apk --dart-define=TEACHER_PORTAL_URL=https://...
  static const String teacherPortalUrl = String.fromEnvironment(
    'TEACHER_PORTAL_URL',
    defaultValue: 'https://teachers.reems.co.in',
  );

  /// Only these hosts are allowed inside the WebView and permitted to invoke
  /// the native screen-share bridge.
  static const Set<String> trustedHosts = {
    'teachers.reems.co.in',
    'reems.co.in',
  };

  /// MethodChannel & EventChannel names shared with Kotlin.
  static const String methodChannelName = 'com.alreems.teacher/screen_share';
  static const String eventChannelName = 'com.alreems.teacher/screen_share_events';

  /// JavaScriptChannel name exposed to the WebView.
  static const String jsChannelName = 'AlreemsBridge';

  /// Returns true if [uri] belongs to a trusted HTTPS Alreems origin
  /// allowed to receive the `window.AlreemsNative` bridge.
  static bool isTrustedOrigin(Uri? uri) {
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();

    if (scheme == 'https' && trustedHosts.contains(host)) {
      return true;
    }

    // Allow exact configured override host (e.g., staging HTTPS or localhost debug).
    final configured = Uri.tryParse(teacherPortalUrl);
    if (configured != null &&
        configured.host.isNotEmpty &&
        host == configured.host.toLowerCase() &&
        (scheme == 'https' ||
            (scheme == 'http' && (host == 'localhost' || host == '10.0.2.2')))) {
      return true;
    }

    return false;
  }

  /// Returns true if [uri] should stay inside the WebView (Alreems subdomains
  /// including backend OAuth endpoints, plus Google Sign-In pages).
  static bool isAllowedInAppNavigation(Uri? uri) {
    if (uri == null) return false;
    if (isTrustedOrigin(uri)) return true;

    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    if (scheme != 'https') return false;

    // Allow any Alreems subdomain (e.g., backend API host for Google OAuth redirects).
    if (host == 'reems.co.in' || host.endsWith('.reems.co.in')) {
      return true;
    }

    // Allow Google OAuth sign-in flow pages inside WebView.
    if (host == 'accounts.google.com' ||
        host.endsWith('.google.com') ||
        host == 'accounts.youtube.com') {
      return true;
    }

    return false;
  }
}
