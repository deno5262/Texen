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
      final local = await load(conv);
      final st = local.copy()
        ..enabled = r['enabled'] == true
        ..auto = r['auto'] == true
        ..showLang = '${r['show_lang'] ?? ''}'
        ..sendLang = '${r['send_lang'] ?? ''}';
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

  /// Banglish (Bangla typed in English letters) -> Bangla script, using Google's input-tools service.
  /// Returns null when it fails. Text without Latin letters is returned unchanged.
  static Future<String?> banglish(String s) async {
    if (!RegExp(r'[A-Za-z]').hasMatch(s)) return s;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = Uri.https('inputtools.google.com', '/request', {
        'text': s,
        'itc': 'bn-t-i0-und',
        'num': '1',
        'cp': '0',
        'cs': '1',
        'ie': 'utf-8',
        'oe': 'utf-8',
        'app': 'test',
      });
      final req = await client.getUrl(uri);
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final j = jsonDecode(await res.transform(utf8.decoder).join()) as List;
      if (j[0] != 'SUCCESS') return null;
      final out = ((j[1] as List)[0] as List)[1] as List;
      final bn = '${out[0]}'.trim();
      return bn.isEmpty ? null : bn;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Returns the translation, or null when it could not be translated (or needs no translation).
  /// With [fromBanglish] the text is first turned into Bangla script, then translated.
  static Future<String?> text(String src, String to, {String ctx = '', bool fromBanglish = false}) async {
    final s = src.trim();
    if (s.isEmpty || to.isEmpty) return null;
    final key = '$to|${fromBanglish ? 'b|' : ''}$s';
    final hit = _cache[key];
    if (hit != null) return hit;
    var input = s;
    if (fromBanglish) input = (await banglish(s)) ?? s;
    final out = await _plain(input, to);
    if (out == null || out.isEmpty || out == s) return null;
    _cache[key] = out;
    return out;
  }

  static Future<String?> _plain(String s, String to) async {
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
      return (j[0] as List).map((e) => (e as List)[0] as String).join();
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
  bool banglishSend; // I type Banglish
  bool banglishRead; // they type Banglish
  bool preview; // show the translation for a check before it is sent
  TrSettings({
    this.enabled = false,
    this.auto = false,
    this.showLang = '',
    this.sendLang = '',
    this.banglishSend = false,
    this.banglishRead = false,
    this.preview = true,
  });

  factory TrSettings.fromJson(Map<String, dynamic> j) => TrSettings(
        enabled: j['enabled'] == true,
        auto: j['auto'] == true,
        showLang: '${j['show'] ?? ''}',
        sendLang: '${j['send'] ?? ''}',
        banglishSend: j['bs'] == true,
        banglishRead: j['br'] == true,
        preview: j['pv'] != false,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'auto': auto,
        'show': showLang,
        'send': sendLang,
        'bs': banglishSend,
        'br': banglishRead,
        'pv': preview,
      };

  TrSettings copy() => TrSettings(
      enabled: enabled,
      auto: auto,
      showLang: showLang,
      sendLang: sendLang,
      banglishSend: banglishSend,
      banglishRead: banglishRead,
      preview: preview);
}
