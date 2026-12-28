import 'package:flutter/material.dart';

import 'config/app_config.dart';
import 'screens/webview_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AlreemsTeacherApp());
}

class AlreemsTeacherApp extends StatelessWidget {
  const AlreemsTeacherApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1E3A8A),
        ),
        useMaterial3: true,
      ),
      home: const WebViewScreen(),
    );
  }
}
