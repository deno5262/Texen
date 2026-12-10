import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';

import '../firebase_options.dart';

final FlutterLocalNotificationsPlugin _local = FlutterLocalNotificationsPlugin();
const String _channelId = 'textgen_messages';
void Function(String conversationId)? _tapHandler;

Future<void> _initLocal() async {
  const init = InitializationSettings(android: AndroidInitializationSettings('ic_stat'));
  await _local.initialize(
    init,
    onDidReceiveNotificationResponse: (r) {
      final p = r.payload;
      if (p != null && p.isNotEmpty) _tapHandler?.call(p);
    },
  );
  await _local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(const AndroidNotificationChannel(
        _channelId,
        'Messages',
        description: 'New message notifications',
        importance: Importance.high,
      ));
}

Future<Uint8List?> _download(String url) async {
  try {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    final req = await client.getUrl(Uri.parse(url));
    final res = await req.close().timeout(const Duration(seconds: 5));
    if (res.statusCode != 200) return null;
    return await consolidateHttpClientResponseBytes(res);
  } catch (_) {
    return null;
  }
}

/// Shows a message notification: TextGen logo (small icon) + sender's profile photo (large icon).
Future<void> _showFromData(Map<String, dynamic> d) async {
  final conv = (d['conversation_id'] as String?) ?? '';
  final title = (d['title'] as String?) ?? 'TextGen';
  final body = (d['body'] as String?) ?? '';
  ByteArrayAndroidBitmap? large;
  final avatar = d['avatar'] as String?;
  if (avatar != null && avatar.isNotEmpty) {
    final bytes = await _download(avatar);
    if (bytes != null) large = ByteArrayAndroidBitmap(bytes);
  }
  await _local.show(
    conv.hashCode & 0x7fffffff,
    title,
    body,
    NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        'Messages',
        channelDescription: 'New message notifications',
        importance: Importance.high,
        priority: Priority.high,
        icon: 'ic_stat',
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.message,
        largeIcon: large,
        color: const Color(0xFF4DD0FF),
        styleInformation: BigTextStyleInformation(body),
      ),
    ),
    payload: conv,
  );
}

@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: TextGenFirebase.options);
  await _initLocal();
  await _showFromData(message.data);
  // tell the sender this phone received the message ("delivered"), even with the app closed
  try {
    await Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey);
    await Supabase.instance.client.rpc('mark_delivered');
  } catch (_) {}
}

/// Firebase is used only for push delivery. Failures never break the app.
class PushService {
  static bool _ready = false;
  static String? _token;

  /// Set by the open chat screen so we do not notify about the chat you are looking at.
  static String? activeConversationId;

  static Future<void> init() async {
    try {
      await Firebase.initializeApp(options: TextGenFirebase.options);
      FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
      await _initLocal();
      FirebaseMessaging.onMessage.listen((m) {
        if (m.data['conversation_id'] != activeConversationId) _showFromData(m.data);
        Supabase.instance.client.rpc('mark_delivered').catchError((_) => null);
      });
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

  /// Opens the chat when the user taps a notification.
  static Future<void> listenOpen(void Function(String conversationId) onOpen) async {
    if (!_ready) return;
    _tapHandler = onOpen;
    try {
      final launch = await _local.getNotificationAppLaunchDetails();
      final id = launch?.notificationResponse?.payload;
      if (launch?.didNotificationLaunchApp == true && id != null && id.isNotEmpty) {
        Future.delayed(const Duration(milliseconds: 800), () => onOpen(id));
      }
    } catch (_) {}
  }

  static Future<void> _save(String token) async {
    _token = token;
    await Supabase.instance.client.rpc('register_device_token_v2', params: {'t': token, 'ver': 2});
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
