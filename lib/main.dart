import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'services/presence_service.dart';
import 'services/push_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey);
  await PushService.init();
  runApp(const TextGenApp());
}

bool _pushRegistered = false;

final supa = Supabase.instance.client;

class TextGenApp extends StatelessWidget {
  const TextGenApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TextGen',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6C4DFF)),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6C4DFF), brightness: Brightness.dark),
      ),
      home: StreamBuilder<AuthState>(
        stream: supa.auth.onAuthStateChange,
        builder: (context, _) {
          final session = supa.auth.currentSession;
          if (session == null) {
            PresenceService.instance.stop();
            _pushRegistered = false;
            return const LoginScreen();
          }
          PresenceService.instance.start();
          if (!_pushRegistered) {
            _pushRegistered = true;
            PushService.registerForUser();
          }
          return const HomeScreen();
        },
      ),
    );
  }
}
