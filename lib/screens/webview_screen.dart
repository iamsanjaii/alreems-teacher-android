import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../config/app_config.dart';
import '../services/native_screen_share_service.dart';
import '../services/webview_bridge_service.dart';

class WebViewScreen extends StatefulWidget {
  const WebViewScreen({super.key});

  @override
  State<WebViewScreen> createState() => _WebViewScreenState();
}

class _WebViewScreenState extends State<WebViewScreen>
    with WidgetsBindingObserver {
  late final WebViewController _controller;
  late final NativeScreenShareService _screenShareService;
  late final WebViewBridgeService _bridgeService;

  int _loadingProgress = 0;
  bool _isInitialLoad = true;
  bool _hasError = false;
  String _errorMessage = 'Unable to load Alreems Teacher. Please check your internet connection.';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _screenShareService = NativeScreenShareService();
    _initWebView();
    _bridgeService = WebViewBridgeService(
      webViewController: _controller,
      screenShareService: _screenShareService,
    );
    _bridgeService.startListening();
    _requestBasePermissions();
  }

  Future<void> _requestBasePermissions() async {
    // Request camera, microphone, and Android 13+ notification permissions up front
    // so live classes and the foreground screen-share notification work smoothly.
    await [
      Permission.camera,
      Permission.microphone,
      Permission.notification,
    ].request();
  }

  void _initWebView() {
    const params = PlatformWebViewControllerCreationParams();
    final controller = WebViewController.fromPlatformCreationParams(params);

    controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFFFFFFFF))
      // Use a standard Android Chrome User-Agent (without "; wv)") so Google OAuth
      // does not block in-app sign-in with 403 disallowed_useragent.
      ..setUserAgent(
        'Mozilla/5.0 (Linux; Android 14; SM-X710) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      )
      ..addJavaScriptChannel(
        AppConfig.jsChannelName,
        onMessageReceived: (message) {
          _bridgeService.handleJavaScriptMessage(message);
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (progress) {
            if (!mounted) return;
            setState(() {
              _loadingProgress = progress;
            });
          },
          onPageStarted: (url) {
            _bridgeService.injectIfTrusted(url);
            if (!mounted) return;
            setState(() {
              _hasError = false;
            });
          },
          onPageFinished: (url) async {
            await _bridgeService.injectIfTrusted(url);
            if (!mounted) return;
            setState(() {
              _isInitialLoad = false;
              _loadingProgress = 100;
            });
          },
          onWebResourceError: (error) {
            // Only show the full error screen for main-frame load failures.
            if (error.isForMainFrame ?? false) {
              if (!mounted) return;
              setState(() {
                _hasError = true;
                _isInitialLoad = false;
                _errorMessage =
                    'Unable to connect to Alreems Teacher. Please check your internet connection and try again.';
              });
            }
          },
          onNavigationRequest: (request) async {
            final uri = Uri.tryParse(request.url);
            if (uri == null) return NavigationDecision.prevent;

            // Keep Alreems subdomains (including backend OAuth endpoints) and Google Sign-In inside WebView.
            if (AppConfig.isAllowedInAppNavigation(uri)) {
              return NavigationDecision.navigate;
            }

            // Open external URLs (PDF links on external hosts, etc.) outside the WebView.
            if (uri.scheme == 'https' || uri.scheme == 'http') {
              await launchUrl(uri, mode: LaunchMode.externalApplication);
              return NavigationDecision.prevent;
            }

            return NavigationDecision.prevent;
          },
        ),
      );

    // Configure Android-specific WebView features (media permissions, cookies, file chooser).
    final platformController = controller.platform;
    if (platformController is AndroidWebViewController) {
      AndroidWebViewController.enableDebugging(false);
      platformController
        ..setMediaPlaybackRequiresUserGesture(false)
        ..setOnPlatformPermissionRequest((request) {
          // Grant camera/microphone requests only for trusted origins.
          _controller.currentUrl().then((url) {
            final uri = url == null ? null : Uri.tryParse(url);
            if (AppConfig.isTrustedOrigin(uri)) {
              request.grant();
            } else {
              request.deny();
            }
          });
        })
        ..setOnShowFileSelector(_handleFileUpload);
    }

    controller.loadRequest(Uri.parse(AppConfig.teacherPortalUrl));
    _controller = controller;
  }

  Future<List<String>> _handleFileUpload(FileSelectorParams params) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: params.mode == FileSelectorMode.openMultiple,
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'ppt', 'pptx', 'jpg', 'jpeg', 'png'],
      );
      if (result == null) return const [];
      return result.files
          .where((file) => file.path != null && file.path!.isNotEmpty)
          .map((file) => Uri.file(file.path!).toString())
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _retry() async {
    setState(() {
      _hasError = false;
      _loadingProgress = 0;
    });
    await _controller.loadRequest(Uri.parse(AppConfig.teacherPortalUrl));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bridgeService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _controller.canGoBack()) {
          await _controller.goBack();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Stack(
            children: [
              if (!_hasError) WebViewWidget(controller: _controller),
              if (_hasError)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.wifi_off_rounded,
                          size: 64,
                          color: Color(0xFF475569),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Connection Problem',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _errorMessage,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Color(0xFF64748B),
                          ),
                        ),
                        const SizedBox(height: 24),
                        FilledButton.icon(
                          onPressed: _retry,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                ),
              if (!_hasError && (_isInitialLoad || _loadingProgress < 100))
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(
                    value: _loadingProgress > 0 && _loadingProgress < 100
                        ? _loadingProgress / 100
                        : null,
                    minHeight: 3,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
