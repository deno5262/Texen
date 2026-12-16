import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../models.dart';
import '../screens/call_screen.dart';

final _db = Supabase.instance.client;

/// Listens for incoming calls (while the app is open) and starts outgoing ones.
/// Signalling goes over Supabase Realtime; when the app is closed a push wakes the phone.
class CallService {
  CallService._();
  static final instance = CallService._();

  static GlobalKey<NavigatorState>? navKey;
  RealtimeChannel? _inbox;
  bool inCall = false;
  final Set<String> _seen = {};

  void start() {
    final me = _db.auth.currentUser?.id;
    if (me == null || _inbox != null) return;
    _inbox = _db.channel('inbox:$me');
    _inbox!
        .onBroadcast(event: 'invite', callback: (p) => _onInvite(Map<String, dynamic>.from(p)))
        .subscribe();
  }

  void stop() {
    final ch = _inbox;
    _inbox = null;
    if (ch != null) _db.removeChannel(ch);
  }

  void _onInvite(Map<String, dynamic> p) {
    final id = p['call_id'] as String?;
    if (id == null || !_seen.add(id)) return;
    sendRinging(id);
    _show(p);
  }

  /// Plain HTTP broadcast (works from a background isolate, no channel needed).
  static Future<void> _post(String topic, String event, Map<String, dynamic> payload) async {
    try {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 6);
      final req = await c.postUrl(Uri.parse('${AppConfig.supabaseUrl}/realtime/v1/api/broadcast'));
      req.headers.set('apikey', AppConfig.supabaseAnonKey);
      req.headers.set('Authorization', 'Bearer ${AppConfig.supabaseAnonKey}');
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode({
        'messages': [
          {'topic': topic, 'event': event, 'payload': payload, 'private': false}
        ]
      })));
      final r = await req.close().timeout(const Duration(seconds: 8));
      await r.drain();
      c.close();
    } catch (_) {}
  }

  /// Tells the caller "this phone got your call" (works from the background push too).
  static Future<void> sendRinging(String callId) => _post('callack:$callId', 'ringing', {});

  /// Caller or callee left: reliable "end" over HTTP (a channel may already be closing).
  static Future<void> sendEnd(String callId, String from) => _post('callroom:$callId', 'end', {'from': from});

  /// Declined from the notification (app closed): the caller's screen ends.
  static Future<void> sendDecline(String callId) => _post('callroom:$callId', 'end', {'from': 'decline'});

  /// Called when the user taps the call notification: payload = call|id|from|video|name|avatar|conv|ts
  void handlePayload(String payload) {
    final a = payload.split('|');
    if (a.length < 8 || a[0] != 'call') return;
    final auto = a.length > 8 && a[8] == 'accept';
    final ts = int.tryParse(a[7]) ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - ts > 45000) return; // too old, caller gave up
    if (!_seen.add(a[1])) return;
    sendRinging(a[1]);
    _show({
      'call_id': a[1],
      'from_id': a[2],
      'video': a[3] == '1',
      'name': a[4],
      'avatar': a[5],
      'conv_id': a[6],
      'auto': auto,
    });
  }

  void _show(Map<String, dynamic> p) {
    final nav = navKey?.currentState;
    if (nav == null) return;
    if (inCall) return; // already busy
    inCall = true;
    final av = (p['avatar'] as String?) ?? '';
    nav.push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CallScreen(
        callId: p['call_id'] as String,
        peerId: p['from_id'] as String,
        peerName: Nick.map[p['from_id'] as String] ?? (p['name'] as String?) ?? '',
        peerAvatar: av.isEmpty ? null : av,
        video: p['video'] == true,
        isCaller: false,
        autoAccept: p['auto'] == true,
      ),
    ));
  }

  Future<void> startCall({
    required String peerId,
    required String peerName,
    String? peerAvatar,
    String? convId,
    required bool video,
  }) async {
    final nav = navKey?.currentState;
    if (nav == null || inCall) return;
    inCall = true;
    final callId = '${DateTime.now().microsecondsSinceEpoch}';
    nav.push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CallScreen(
        callId: callId,
        peerId: peerId,
        peerName: peerName,
        peerAvatar: peerAvatar,
        convId: convId,
        video: video,
        isCaller: true,
      ),
    ));
  }
}
