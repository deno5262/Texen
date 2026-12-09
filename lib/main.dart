import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'l10n.dart';
import 'models.dart';
import 'screens/chat_screen.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'services/fx.dart';
import 'services/presence_service.dart';
import 'services/push_service.dart';
import 'widgets/hud.dart';

final navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey);
  await loadLang();
  await Fx.init();
  await PushService.init();
  runApp(const TextGenApp());
}

final supa = Supabase.instance.client;
bool _pushRegistered = false;

Future<void> _openConversation(String id) async {
  try {
    final info = await ChatRepo.load(id);
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => ChatScreen(info: info)));
  } catch (_) {}
}

class TextGenApp extends StatelessWidget {
  const TextGenApp({super.key});

  @override
  Widget build(BuildContext context) {
    return LangScope(
      notifier: langNotifier,
      child: MaterialApp(
        title: 'TextGen',
        debugShowCheckedModeBanner: false,
        navigatorKey: navigatorKey,
        theme: hudTheme(),
        builder: (context, child) => HudBackground(child: child ?? const SizedBox()),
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
              PushService.listenOpen(_openConversation);
            }
            return const HomeScreen();
          },
        ),
      ),
    );
  }
}
