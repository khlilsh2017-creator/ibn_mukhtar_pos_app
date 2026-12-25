import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'core/api_client.dart';
import 'core/app_theme.dart';
import 'screens/login_screen.dart';
import 'screens/main_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ApiClient.instance.init();
  runApp(const IbnMukhtarPosApp());
}

class IbnMukhtarPosApp extends StatelessWidget {
  const IbnMukhtarPosApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ابن المختار POS',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme(),
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: ApiClient.instance.isLoggedIn ? const MainShell() : const LoginScreen(),
    );
  }
}
