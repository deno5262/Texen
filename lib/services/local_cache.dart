import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Tiny on-phone cache so lists and chats appear instantly (even offline) and refresh in the background.
/// Keys include the user id, so another account on the same phone never sees them.
class LocalCache {
  static SharedPreferences? _p;

  static Future<SharedPreferences> _sp() async => _p ??= await SharedPreferences.getInstance();

  static String _k(String key) {
    final me = Supabase.instance.client.auth.currentUser?.id ?? 'anon';
    return 'cache_${me}_$key';
  }

  static Future<void> put(String key, Object value) async {
    try {
      (await _sp()).setString(_k(key), jsonEncode(value));
    } catch (_) {}
  }

  static Future<dynamic> get(String key) async {
    try {
      final s = (await _sp()).getString(_k(key));
      return s == null ? null : jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  /// Called on logout.
  static Future<void> clearAll() async {
    try {
      final sp = await _sp();
      for (final k in sp.getKeys().where((k) => k.startsWith('cache_')).toList()) {
        await sp.remove(k);
      }
    } catch (_) {}
  }
}
