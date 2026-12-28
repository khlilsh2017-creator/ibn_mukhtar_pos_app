import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'core/api_client.dart';
import 'core/local_store.dart';
import 'core/app_theme.dart';
import 'core/notification_service.dart';
import 'core/offline_expense_queue.dart';
import 'core/offline_order_queue.dart';
import 'screens/login_screen.dart';
import 'screens/main_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  } catch (_) {}
  await ThemeController.instance.init();
  await ApiClient.instance.init();
  await LocalDataStore.instance.init();
  await NotificationService.instance.init();
  await OfflineExpenseQueue.instance.init();
  await OfflineOrderQueue.instance.init();
  // Auto-resolve LAN vs Cloudflare Tunnel in background without delaying launch
  unawaited(() async {
    await ApiClient.instance.resolveBestConnection(allowSubnetScan: true, silent: true);
    if (ApiClient.instance.isLoggedIn && !ApiClient.instance.isOffline) {
      await ApiClient.instance.syncCatalogDelta(silent: true);
    }
  }());
  runApp(const IbnMukhtarPosApp());
}

class IbnMukhtarPosApp extends StatelessWidget {
  const IbnMukhtarPosApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (context, _) {
        return MaterialApp(
          title: 'إدارة لمسات منزلية',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          themeMode: ThemeController.instance.mode,
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: ApiClient.instance.isLoggedIn ? const MainShell() : const LoginScreen(),
        );
      },
    );
  }
}
