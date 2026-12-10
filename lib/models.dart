import 'package:supabase_flutter/supabase_flutter.dart';

/// Private nicknames the signed-in user gave to other people.
class Nick {
  static Map<String, String> map = {};

  static Future<void> load() async {
    try {
      final rows = await Supabase.instance.client.from('nicknames').select('target_id, nickname');
      map = {for (final r in rows) r['target_id'] as String: r['nickname'] as String};
    } catch (_) {}
  }

  static Future<void> set(String targetId, String? nickname) async {
    final db = Supabase.instance.client;
    final me = db.auth.currentUser!.id;
    if (nickname == null || nickname.trim().isEmpty) {
      await db.from('nicknames').delete().eq('user_id', me).eq('target_id', targetId);
      map.remove(targetId);
    } else {
      await db.from('nicknames').upsert(
          {'user_id': me, 'target_id': targetId, 'nickname': nickname.trim()},
          onConflict: 'user_id,target_id');
      map[targetId] = nickname.trim();
    }
  }

  /// Nickname if set, otherwise the real display name.
  static String of(Map<String, dynamic>? p) {
    if (p == null) return '';
    return map[p['id']] ?? ((p['display_name'] as String?) ?? '');
  }
}

class ConvInfo {
  final String id;
  final bool isGroup;
  String? groupTitle;
  String? photoUrl;
  final List<Map<String, dynamic>> members; // profile rows, including me

  ConvInfo({required this.id, required this.isGroup, this.groupTitle, this.photoUrl, required this.members});

  Map<String, dynamic>? other(String me) {
    for (final m in members) {
      if (m['id'] != me) return m;
    }
    return null;
  }

  Map<String, dynamic>? member(String id) {
    for (final m in members) {
      if (m['id'] == id) return m;
    }
    return null;
  }

  String title(String me) => isGroup ? (groupTitle ?? 'Group') : (other(me) == null ? 'Chat' : Nick.of(other(me)));
  String? avatar(String me) => isGroup ? photoUrl : other(me)?['avatar_url'] as String?;
}

class ChatRepo {
  static final _db = Supabase.instance.client;

  static Future<ConvInfo> load(String id) async {
    final c = await _db.from('conversations').select().eq('id', id).single();
    final rows = await _db.from('conversation_members').select('profiles(*)').eq('conversation_id', id);
    final members = <Map<String, dynamic>>[
      for (final r in rows) Map<String, dynamic>.from(r['profiles'] as Map),
    ];
    return ConvInfo(
      id: id,
      isGroup: c['is_group'] == true,
      groupTitle: c['title'] as String?,
      photoUrl: c['photo_url'] as String?,
      members: members,
    );
  }
}
