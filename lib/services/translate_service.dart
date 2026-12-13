import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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

  /// Per-chat settings: kept on the phone, and on the server so notifications can be translated too.
  static Future<TrSettings> load(String conv) async {
    var st = TrSettings();
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('trs_$conv');
      if (raw != null) st = TrSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {}
    return st;
  }

  /// Refresh from the server (used when a chat opens, e.g. after reinstalling).
  static Future<TrSettings?> loadRemote(String conv) async {
    try {
      final db = Supabase.instance.client;
      final r = await db
          .from('chat_translate')
          .select()
          .eq('conversation_id', conv)
          .eq('user_id', db.auth.currentUser!.id)
          .maybeSingle()
          .timeout(const Duration(seconds: 5));
      if (r == null) return null;
      final st = TrSettings(
        enabled: r['enabled'] == true,
        auto: r['auto'] == true,
        showLang: '${r['show_lang'] ?? ''}',
        sendLang: '${r['send_lang'] ?? ''}',
      );
      final p = await SharedPreferences.getInstance();
      await p.setString('trs_$conv', jsonEncode(st.toJson()));
      return st;
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(String conv, TrSettings st) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('trs_$conv', jsonEncode(st.toJson()));
    } catch (_) {}
    try {
      final db = Supabase.instance.client;
      await db.from('chat_translate').upsert({
        'user_id': db.auth.currentUser!.id,
        'conversation_id': conv,
        'enabled': st.enabled,
        'auto': st.auto,
        'show_lang': st.showLang,
        'send_lang': st.sendLang,
      }, onConflict: 'user_id,conversation_id');
    } catch (_) {}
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

class TrSettings {
  bool enabled; // translator on: messages get a translate button
  bool auto; // translate automatically (incoming and outgoing)
  String showLang; // language I read
  String sendLang; // language my messages go in
  TrSettings({this.enabled = false, this.auto = false, this.showLang = '', this.sendLang = ''});

  factory TrSettings.fromJson(Map<String, dynamic> j) => TrSettings(
        enabled: j['enabled'] == true,
        auto: j['auto'] == true,
        showLang: '${j['show'] ?? ''}',
        sendLang: '${j['send'] ?? ''}',
      );

  Map<String, dynamic> toJson() => {'enabled': enabled, 'auto': auto, 'show': showLang, 'send': sendLang};

  TrSettings copy() => TrSettings(enabled: enabled, auto: auto, showLang: showLang, sendLang: sendLang);
}
