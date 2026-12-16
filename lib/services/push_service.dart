import 'call_service.dart';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import 'ringtone_service.dart';
import 'fx.dart';
import 'lock_service.dart';
import 'avatar_cache.dart';
import 'bubble_service.dart';

import '../firebase_options.dart';

const MethodChannel _shortcutCh = MethodChannel('textgen/shortcut');
final FlutterLocalNotificationsPlugin _local = FlutterLocalNotificationsPlugin();
const String _channelId = 'textgen_messages';
void Function(String conversationId)? _tapHandler;

String _icon = 'ic_stat';

/// "Decline" pressed on the call notification while the app is closed.
@pragma('vm:entry-point')
void callActionBackground(NotificationResponse r) {
  final p = r.payload ?? '';
  if (p.startsWith('call|') && r.actionId == 'decline') {
    final a = p.split('|');
    if (a.length > 1) CallService.sendDecline(a[1]);
  }
}

Future<void> _initLocal() async {
  void onTap(NotificationResponse r) {
    var p = r.payload;
    if (p == null || p.isEmpty) return;
    if (p.startsWith('call|') && r.actionId == 'accept') p = '$p|accept';
    _tapHandler?.call(p);
  }

  try {
    await _local.initialize(
      const InitializationSettings(android: AndroidInitializationSettings('ic_stat')),
      onDidReceiveNotificationResponse: onTap,
      onDidReceiveBackgroundNotificationResponse: callActionBackground,
    );
  } catch (_) {
    // the small icon was not found in this build: fall back to the app launcher icon
    _icon = '@mipmap/ic_launcher';
    await _local.initialize(
      const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      onDidReceiveNotificationResponse: onTap,
      onDidReceiveBackgroundNotificationResponse: callActionBackground,
    );
  }
  await _local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(const AndroidNotificationChannel(
        'textgen_calls',
        'Calls',
        description: 'Incoming calls',
        importance: Importance.max,
      ));
  await _local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(const AndroidNotificationChannel(
        _channelId,
        'Messages',
        description: 'New message notifications',
        importance: Importance.max,
      ));
  // used when the floating bubble is on: the message only sits in the shade, no pop-up and no second sound
  await _local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(const AndroidNotificationChannel(
        'textgen_quiet',
        'Messages (with bubble)',
        description: 'Quiet message notifications while the floating bubble is on',
        importance: Importance.low,
        playSound: false,
        enableVibration: false,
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
Future<void> _showCall(Map<String, dynamic> d) async {
  final ts = int.tryParse((d['ts'] as String?) ?? '') ?? 0;
  if (DateTime.now().millisecondsSinceEpoch - ts > 45000) return; // caller already gave up
  final id = (d['call_id'] as String?) ?? '';
  final name = (d['name'] as String?) ?? 'TextGen';
  final video = d['video'] == '1';
  CallService.sendRinging(id); // the caller sees "Ringing…" even though this app is closed
  final payload = [
    'call', id, d['from_id'] ?? '', video ? '1' : '0', name, d['avatar'] ?? '', d['conv_id'] ?? '', '$ts'
  ].join('|');
  // the chosen built-in ringtone becomes the notification sound (a channel's sound cannot change later, so one channel per tone)
  var rid = await Ringtone.getId();
  if (!Ringtone.builtin.containsKey(rid)) rid = 'ring';
  final rawName = rid == 'ring' ? 'call_ring' : 'call_$rid';
  final chan = 'textgen_call_$rid';
  await _local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(AndroidNotificationChannel(
        chan,
        'Calls',
        description: 'Incoming calls',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound(rawName),
        enableVibration: true,
        vibrationPattern: Int64List.fromList(<int>[0, 800, 600, 800, 600, 800]),
      ));
  await _local.show(
    id.hashCode & 0x7fffffff,
    name,
    video ? 'Incoming video call' : 'Incoming voice call',
    NotificationDetails(
      android: AndroidNotificationDetails(
        chan,
        'Calls',
        channelDescription: 'Incoming calls',
        importance: Importance.max,
        priority: Priority.max,
        icon: _icon,
        category: AndroidNotificationCategory.call,
        fullScreenIntent: true,
        ongoing: true,
        autoCancel: false,
        timeoutAfter: 45000,
        visibility: NotificationVisibility.public,
        color: const Color(0xFF4DD0FF),
        playSound: true,
        sound: RawResourceAndroidNotificationSound(rawName),
        additionalFlags: Int32List.fromList(<int>[4]), // keep ringing until answered
        actions: <AndroidNotificationAction>[
          const AndroidNotificationAction('decline', 'Decline', cancelNotification: true, showsUserInterface: false),
          const AndroidNotificationAction('accept', 'Answer', cancelNotification: true, showsUserInterface: true),
        ],
      ),
    ),
    payload: payload,
  );
  await BubbleService.show(name);
}

Future<Map<String, String>?> _showFromData(Map<String, dynamic> d) async {
  if (d['type'] == 'call_cancel') {
    try {
      await _local.cancel(((d['call_id'] as String?) ?? '').hashCode & 0x7fffffff);
    } catch (_) {}
    await BubbleService.hide();
    return null;
  }
  if (d['type'] == 'call') {
    await _showCall(d);
    return null;
  }
  final conv = (d['conversation_id'] as String?) ?? '';
  var title = (d['title'] as String?) ?? 'TextGen';
  final body = (d['body'] as String?) ?? '';
  var senderName = (d['sender'] as String?) ?? title;
  var text = (d['text'] as String?) ?? body;
  // hidden / locked chats: show only what the user allowed
  var shownBody = body;
  var showAvatar = true;
  final rule = conv.isEmpty ? null : await LockService.notificationRule(conv);
  if (rule != null) {
    final mode = rule['text'] as String;
    text = mode == 'full' ? text : (mode == 'dots' ? '• • •' : '🔒');
    shownBody = text;
    if (rule['name'] != true) {
      final first = senderName.isEmpty ? '?' : String.fromCharCodes(senderName.runes.take(1)).toUpperCase();
      title = first;
      senderName = first;
    }
    showAvatar = rule['avatar'] == true;
  }
  final isGroup = d['is_group'] == '1' || d['is_group'] == 'true';
  final bubbleOn = await BubbleService.isOn();
  ByteArrayAndroidIcon? icon;
  Uint8List? avatarBytes;
  final avatar = !showAvatar ? null : d['avatar'] as String?;
  if (avatar != null && avatar.isNotEmpty) {
    avatarBytes = await AvatarCache.load(avatar);
  }
  // round, ringed picture (letter on a dark disc when there is no photo)
  try {
    final round = await _shortcutCh.invokeMethod<Uint8List>('circle', {'icon': avatarBytes, 'name': senderName});
    if (round != null) avatarBytes = round;
  } catch (_) {}
  if (avatarBytes != null) icon = ByteArrayAndroidIcon(avatarBytes);
  // a conversation shortcut makes Android show the sender's picture on the left, even when collapsed
  var shortcutOk = false;
  if (conv.isNotEmpty) {
    try {
      shortcutOk = (await _shortcutCh.invokeMethod<bool>('publish', {
            'id': conv,
            'name': isGroup ? title : senderName,
            'icon': avatarBytes,
          })) ==
          true;
    } catch (_) {}
  }
  // MessagingStyle puts the sender's picture on the LEFT, like Messenger / WhatsApp
  final person = Person(name: senderName, key: (d['sender_id'] as String?) ?? 'u_$senderName', important: true, icon: icon);
  final style = MessagingStyleInformation(
    const Person(name: 'Me'),
    conversationTitle: isGroup ? title : null,
    groupConversation: isGroup,
    messages: [Message(text, DateTime.now(), person)],
  );
  final quiet = bubbleOn;
  final tone = await Fx.getTone(conv: conv);
  // our own tone: use a channel without system sound and play it ourselves (bubble mode is always silent here)
  final own = !quiet && tone != 'system';
  if (own) {
    await _local
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(const AndroidNotificationChannel(
          'textgen_own',
          'Messages (custom sound)',
          description: 'Message notifications that play the tone chosen in Settings',
          importance: Importance.max,
          playSound: false,
          enableVibration: true,
        ));
    Fx.playTone(tone);
  }
  await _local.show(
    conv.hashCode & 0x7fffffff,
    title,
    shownBody,
    NotificationDetails(
      android: AndroidNotificationDetails(
        quiet ? 'textgen_quiet' : (own ? 'textgen_own' : _channelId),
        quiet ? 'Messages (with bubble)' : 'Messages',
        channelDescription: 'New message notifications',
        importance: quiet ? Importance.low : Importance.max,
        priority: quiet ? Priority.low : Priority.max,
        playSound: !quiet && !own,
        ticker: title,
        icon: _icon,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.message,
        color: const Color(0xFF4DD0FF),
        shortcutId: shortcutOk ? conv : null,
        styleInformation: style,
      ),
    ),
    payload: conv,
  );
  // the notification is already posted; the bubble comes last, so a bubble problem can never cost the message
  if (bubbleOn) {
    final tone0 = await Fx.getTone(conv: conv);
    Fx.playTone(tone0 == 'system' ? 'ping' : tone0); // the notification itself is silent in bubble mode
    await BubbleService.show(senderName,
        text: text, avatar: showAvatar ? (d['avatar'] as String? ?? '') : '', conv: conv);
  }
  return {
    'name': senderName,
    'text': text,
    'avatar': showAvatar && avatarBytes != null ? (d['avatar'] as String? ?? '') : '',
    'conv': conv,
  };
}

@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: TextGenFirebase.options);
  // 1) tell the sender this phone got the message ("delivered") right away, even with the app closed
  Future<void>? delivered;
  try {
    await Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey);
    delivered = Supabase.instance.client
        .rpc('mark_delivered')
        .timeout(const Duration(seconds: 8))
        .then((_) {}, onError: (_) {});
  } catch (_) {}
  // 2) the notification  3) the bubble (inside _showFromData, last)
  try {
    await _initLocal();
    await _showFromData(message.data);
  } catch (_) {}
  try {
    await delivered;
  } catch (_) {}
}

/// Firebase is used only for push delivery. Failures never break the app.
class PushService {
  static bool _ready = false;
  static bool _localOk = false;
  static bool _tokenSaved = false;
  static bool _listening = false;
  static String? _token;
  static String _permission = 'unknown';
  static String? lastError;

  /// Set by the open chat screen so we do not notify about the chat you are looking at.
  static String? activeConversationId;

  static Future<void> init() async {
    try {
      await Firebase.initializeApp(options: TextGenFirebase.options);
      FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
      _ready = true;
    } catch (e) {
      lastError = 'firebase: $e';
    }
    try {
      await _initLocal();
      _localOk = true;
    } catch (e) {
      lastError = 'local: $e';
    }
    if (_ready) {
      try {
        FirebaseMessaging.onMessage.listen((m) {
          if (m.data['type'] == 'call') return; // the open app already gets it live
          // app is open: no notification and no bubble, just a different sound for another chat
          if (m.data['conversation_id'] != activeConversationId) Fx.ping();
          Supabase.instance.client.rpc('mark_delivered').catchError((_) => null);
        });
      } catch (e) {
        lastError = 'listen: $e';
      }
    }
  }

  /// Call after login (and on every app start): asks permission and saves this phone's token.
  static Future<void> registerForUser() async {
    if (_localOk) {
      try {
        await _local
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
        final sp = await SharedPreferences.getInstance();
        if (sp.getBool('fsi_asked') != true) {
          await sp.setBool('fsi_asked', true);
          // Android 14+: lets an incoming call open over the lock screen
          await _local
              .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
              ?.requestFullScreenIntentPermission();
        }
      } catch (e) {
        lastError = 'permission(local): $e';
      }
    }
    if (!_ready) return;
    try {
      final fm = FirebaseMessaging.instance;
      final st = await fm.requestPermission(alert: true, badge: true, sound: true);
      _permission = st.authorizationStatus.name;
    } catch (e) {
      lastError = 'permission: $e';
    }
    try {
      _token = await FirebaseMessaging.instance.getToken();
      if (_token != null) await _save(_token!);
      if (!_listening) {
        _listening = true;
        FirebaseMessaging.instance.onTokenRefresh.listen((t) => _save(t).catchError((_) {}));
      }
    } catch (e) {
      lastError = 'token: $e';
    }
  }

  static Future<void> cancelCall(String callId) async {
    try {
      await _local.cancel(callId.hashCode & 0x7fffffff);
    } catch (_) {}
  }

  /// Opens the chat when the user taps a notification.
  static Future<void> listenOpen(void Function(String conversationId) onOpen) async {
    _tapHandler = onOpen;
    if (!_localOk) return;
    try {
      final launch = await _local.getNotificationAppLaunchDetails();
      final raw = launch?.notificationResponse?.payload;
      if (launch?.didNotificationLaunchApp == true && raw != null && raw.isNotEmpty) {
        final String id = (raw.startsWith('call|') && launch?.notificationResponse?.actionId == 'accept') ? '$raw|accept' : raw;
        Future.delayed(const Duration(milliseconds: 800), () => onOpen(id));
      }
    } catch (_) {}
  }

  static Future<void> _save(String token) async {
    _token = token;
    await Supabase.instance.client.rpc('register_device_token_v2', params: {'t': token, 'ver': 2});
    _tokenSaved = true;
  }

  /// Human-readable status for the "Notification check" screen.
  static Future<List<String>> diagnose() async {
    final out = <String>[];
    out.add('Firebase: ${_ready ? 'OK' : 'FAILED'}');
    out.add('Local notifications: ${_localOk ? 'OK' : 'FAILED'}');
    out.add('Permission: $_permission');
    try {
      final on = await _local
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.areNotificationsEnabled();
      out.add('Android notifications enabled: ${on ?? 'unknown'}');
    } catch (_) {}
    out.add('Phone token: ${_token == null ? 'none' : 'yes'}');
    out.add('Saved on server: ${_tokenSaved ? 'yes' : 'no'}');
    if (lastError != null) out.add('Last error: $lastError');
    return out;
  }

  /// Shows a local test notification (no server involved).
  static Future<void> test() async {
    await _showFromData({
      'conversation_id': '',
      'title': 'TextGen',
      'body': 'Test notification',
      'avatar': '',
    });
  }

  /// Call before logout so the old account stops getting this phone's notifications.
  static Future<void> unregister() async {
    try {
      if (_token != null) {
        await Supabase.instance.client.from('device_tokens').delete().eq('token', _token!);
        _tokenSaved = false;
      }
    } catch (_) {}
  }
}
