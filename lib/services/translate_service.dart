import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Chat translation: incoming messages shown in my language, my messages sent in the other person's language.
/// Uses Google's public translate endpoint (no key). On any failure the original text is kept.
class Translate {
  static const langs = <String, String>{
    'bn': 'বাংলা',
    'en': 'English',
    'hi': 'हिन्दी',
    'ar': 'العربية',
    'ur': 'اردو',
    'es': 'Español',
    'fr': 'Français',
    'de': 'Deutsch',
    'pt': 'Português',
    'ru': 'Русский',
    'tr': 'Türkçe',
    'id': 'Bahasa Indonesia',
    'ms': 'Bahasa Melayu',
    'zh-CN': '中文',
    'ja': '日本語',
    'ko': '한국어',
    'it': 'Italiano',
    'ta': 'தமிழ்',
    'ne': 'नेपाली',
    'th': 'ไทย',
    'vi': 'Tiếng Việt',
    'fa': 'فارسی',
  };

  static final Map<String, String> _cache = {};

  /// Per-chat settings (kept on the phone). '' = off.
  static Future<String> getIn(String conv) async {
    final p = await SharedPreferences.getInstance();
    return p.getString('tr_in_$conv') ?? '';
  }

  static Future<String> getOut(String conv) async {
    final p = await SharedPreferences.getInstance();
    return p.getString('tr_out_$conv') ?? '';
  }

  static Future<void> setIn(String conv, String lang) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('tr_in_$conv', lang);
  }

  static Future<void> setOut(String conv, String lang) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('tr_out_$conv', lang);
  }

  /// Returns the translation, or null when it could not be translated (or needs no translation).
  static Future<String?> text(String src, String to) async {
    final s = src.trim();
    if (s.isEmpty || to.isEmpty) return null;
    final key = '$to|$s';
    final hit = _cache[key];
    if (hit != null) return hit;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = Uri.https('translate.googleapis.com', '/translate_a/single', {
        'client': 'gtx',
        'sl': 'auto',
        'tl': to,
        'dt': 't',
        'q': s,
      });
      final req = await client.getUrl(uri);
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join();
      final j = jsonDecode(body) as List;
      final parts = j[0] as List;
      final out = parts.map((e) => (e as List)[0] as String).join();
      final srcLang = j.length > 2 ? '${j[2]}' : '';
      if (srcLang == to.split('-').first || out.trim() == s) return null; // already in that language
      _cache[key] = out;
      return out;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
