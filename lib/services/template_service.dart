import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A message template wraps what you type: "{msg}" stands for the message,
/// e.g. "{msg}...!!" or "..---{msg}".
class MsgTemplate {
  String name;
  String type; // all | question | normal
  String pattern;
  MsgTemplate(this.name, this.type, this.pattern);

  String apply(String msg) => pattern.contains('{msg}') ? pattern.replaceAll('{msg}', msg) : '$msg$pattern';

  Map<String, dynamic> toJson() => {'n': name, 't': type, 'p': pattern};
  factory MsgTemplate.fromJson(Map<String, dynamic> j) => MsgTemplate('${j['n']}', '${j['t'] ?? 'all'}', '${j['p']}');
}

class Templates {
  static List<MsgTemplate> list = [];
  static bool auto = false; // add the matching template to every message
  static bool loaded = false;

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('tpl_list');
      list = raw == null
          ? []
          : [for (final e in jsonDecode(raw) as List) MsgTemplate.fromJson(Map<String, dynamic>.from(e as Map))];
      auto = p.getBool('tpl_auto') ?? false;
    } catch (_) {}
    loaded = true;
  }

  static Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('tpl_list', jsonEncode([for (final t in list) t.toJson()]));
      await p.setBool('tpl_auto', auto);
    } catch (_) {}
  }

  static bool isQuestion(String s) {
    final x = s.trim();
    return x.endsWith('?') || x.endsWith('？') || x.endsWith('?!');
  }

  /// Template that fits this text for automatic mode (question / normal / any), or null.
  static MsgTemplate? forText(String text) {
    final q = isQuestion(text);
    for (final t in list) {
      if (t.type == (q ? 'question' : 'normal')) return t;
    }
    for (final t in list) {
      if (t.type == 'all') return t;
    }
    return null;
  }
}
