import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'l10n.dart';
import 'services/lock_service.dart';
import 'services/outbox.dart';
import 'models.dart';
import 'screens/chat_screen.dart';
import 'screens/home_screen.dart';
import 'screens/bubble_panel.dart';
import 'screens/login_screen.dart';
import 'services/bubble_service.dart';
import 'services/call_service.dart';
import 'services/fx.dart';
import 'services/presence_service.dart';
import 'services/push_service.dart';
import 'widgets/hud.dart';

final navigatorKey = GlobalKey<NavigatorState>();

/// The floating bubble is a second small Flutter view; Android looks for this function in main.dart.
@pragma('vm:entry-point')
void overlayMain() => bubbleMain();

/// The pull-down chat window of the floating bubble (BubbleActivity) starts here.
@pragma('vm:entry-point')
Future<void> bubbleChatMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey);
  await loadLang();
  await HC.loadTheme();
  Outbox.init();
  try {
    await LockService.instance.init();
  } catch (_) {}
  try {
    await Fx.init();
  } catch (_) {}
  runApp(const BubblePanelApp());
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey);
  await loadLang();
  await HC.loadTheme();
  Outbox.init();
  await LockService.instance.init();
  await Fx.init();
  await PushService.init();
  CallService.navKey = navigatorKey;
  WidgetsBinding.instance.addObserver(_Life());
  runApp(const TextGenApp());
}

/// Hides the floating bubble whenever the app itself is on screen.
class _Life with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      BubbleService.hide();
      BubbleService.takePending().then((id) {
        if (id != null) _openConversation(id);
      });
    }
  }
}

void _onTap(String payload) {
  if (payload.startsWith('call|')) {
    CallService.instance.handlePayload(payload);
  } else {
    _openConversation(payload);
  }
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
    // the theme id is the key: changing the theme rebuilds the whole app with the new colours
    return ValueListenableBuilder<String>(
      valueListenable: HC.themeId,
      builder: (context, themeId, _) => KeyedSubtree(key: ValueKey(themeId), child: _app()),
    );
  }

  Widget _app() {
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
              CallService.instance.stop();
              _pushRegistered = false;
              return const LoginScreen();
            }
            PresenceService.instance.start();
            CallService.instance.start();
            if (!_pushRegistered) {
              _pushRegistered = true;
              PushService.registerForUser();
              PushService.listenOpen(_onTap);
            }
            return const HomeScreen();
          },
        ),
      ),
    );
  }
}
