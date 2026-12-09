import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../firebase_options.dart';

@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: TextGenFirebase.options);
}

/// Firebase is used only for push notifications. Failures never break the app.
class PushService {
  static bool _ready = false;
  static String? _token;

  static Future<void> init() async {
    try {
      await Firebase.initializeApp(options: TextGenFirebase.options);
      FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
      _ready = true;
    } catch (_) {}
  }

  /// Call after login: asks permission and saves this phone's token.
  static Future<void> registerForUser() async {
    if (!_ready) return;
    try {
      final fm = FirebaseMessaging.instance;
      await fm.requestPermission();
      _token = await fm.getToken();
      if (_token != null) await _save(_token!);
      fm.onTokenRefresh.listen(_save);
    } catch (_) {}
  }

  static Future<void> _save(String token) async {
    _token = token;
    await Supabase.instance.client.rpc('register_device_token', params: {'t': token});
  }

  /// Call before logout so the old account stops getting this phone's notifications.
  static Future<void> unregister() async {
    try {
      if (_token != null) {
        await Supabase.instance.client.from('device_tokens').delete().eq('token', _token!);
      }
    } catch (_) {}
  }
}
