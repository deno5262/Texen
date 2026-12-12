import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Messages that are written while the internet is bad or off. They show at once in the chat as
/// "Sending…", are kept on the phone, and go out by themselves as soon as the connection is back.
class Outbox {
  static final List<Map<String, dynamic>> _items = [];
  static final StreamController<Map<String, dynamic>> _sent = StreamController.broadcast();
  static Stream<Map<String, dynamic>> get sent => _sent.stream;
  static Timer? _timer;
  static bool _busy = false;
  static bool _loaded = false;

  static SupabaseClient get _db => Supabase.instance.client;

  static String newId() {
    final r = math.Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
    return '${h(0)}${h(1)}${h(2)}${h(3)}-${h(4)}${h(5)}-${h(6)}${h(7)}-${h(8)}${h(9)}-'
        '${h(10)}${h(11)}${h(12)}${h(13)}${h(14)}${h(15)}';
  }

  static Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('outbox');
      if (raw != null) {
        for (final r in jsonDecode(raw) as List) {
          _items.add(Map<String, dynamic>.from(r as Map));
        }
      }
    } catch (_) {}
    if (_items.isNotEmpty) _start();
  }

  static Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('outbox', jsonEncode(_items));
    } catch (_) {}
  }

  /// Pending rows of one conversation (newest first), already shaped like message rows.
  static List<Map<String, dynamic>> forConv(String convId) => [
        for (final r in _items.reversed)
          if (r['conversation_id'] == convId) {...r, '_pending': true}
      ];

  /// [row] needs: id, conversation_id, sender_id, kind, body (+ optional reply_to, scale, media_url, ...).
  static Future<void> add(Map<String, dynamic> row) async {
    _items.add(row);
    await _save();
    _start();
    flush();
  }

  static void _start() {
    _timer ??= Timer.periodic(const Duration(seconds: 5), (_) => flush());
  }

  static Future<void> flush() async {
    if (_busy || _items.isEmpty) return;
    _busy = true;
    try {
      while (_items.isNotEmpty) {
        final r = _items.first;
        final payload = Map<String, dynamic>.from(r)
          ..remove('_pending')
          ..remove('created_at');
        Map<String, dynamic>? saved;
        try {
          saved = Map<String, dynamic>.from(await _db.from('messages').insert(payload).select().single());
        } on PostgrestException catch (e) {
          if (e.code == '23505') {
            // it already arrived on an earlier try
            try {
              saved = Map<String, dynamic>.from(await _db.from('messages').select().eq('id', r['id']).single());
            } catch (_) {}
          } else if (e.code != null && e.code!.startsWith('23')) {
            saved = null;
            _items.removeAt(0); // the server refuses this message for good: drop it
            await _save();
            continue;
          } else {
            break; // trouble on the way: try again later
          }
        } catch (_) {
          break; // no internet: try again later
        }
        if (saved == null) break;
        _items.removeAt(0);
        await _save();
        _sent.add(saved);
        _db.functions.invoke('send-push', body: {'message_id': saved['id']}).catchError((_) => FunctionResponse(status: 0));
      }
    } finally {
      _busy = false;
      if (_items.isEmpty) {
        _timer?.cancel();
        _timer = null;
      }
    }
  }
}
