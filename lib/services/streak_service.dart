import 'package:supabase_flutter/supabase_flutter.dart';

/// Days in a row on which every side of a chat sent at least one message (like a TikTok / Snapchat streak).
class Streak {
  static final Map<String, int> _cache = {};

  static int cached(String conv) => _cache[conv] ?? 0;

  static Future<int> load(String conv) async {
    try {
      final r = await Supabase.instance.client
          .rpc('chat_streak', params: {'cid': conv, 'tz_min': DateTime.now().timeZoneOffset.inMinutes})
          .timeout(const Duration(seconds: 6));
      final n = (r as num?)?.toInt() ?? 0;
      _cache[conv] = n;
      return n;
    } catch (_) {
      return _cache[conv] ?? 0;
    }
  }
}
