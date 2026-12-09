import 'package:supabase_flutter/supabase_flutter.dart';

class ConvInfo {
  final String id;
  final bool isGroup;
  final String? groupTitle;
  final List<Map<String, dynamic>> members; // profile rows, including me

  ConvInfo({required this.id, required this.isGroup, this.groupTitle, required this.members});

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

  String title(String me) => isGroup ? (groupTitle ?? 'Group') : ((other(me)?['display_name'] as String?) ?? 'Chat');
  String? avatar(String me) => isGroup ? null : other(me)?['avatar_url'] as String?;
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
      members: members,
    );
  }
}
