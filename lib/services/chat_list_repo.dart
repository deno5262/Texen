import 'package:supabase_flutter/supabase_flutter.dart';

import '../models.dart';
import 'local_cache.dart';

class ChatPreview {
  final ConvInfo info;
  final Map<String, dynamic>? last;
  final int unread;
  final Map<String, dynamic> prefs;
  final DateTime? otherReadAt; // for 1-to-1 chats: when the other person last read

  /// How much we talk (recent message count) – used to order the stories row.
  int score = 0;

  ChatPreview(this.info, this.last, this.unread, this.prefs, this.otherReadAt);

  bool get pinned => prefs['pinned'] == true;
  bool get archived => prefs['archived'] == true;
  bool get markedUnread => prefs['marked_unread'] == true;
  bool get muted {
    final v = prefs['muted_until'] as String?;
    return v != null && DateTime.parse(v).isAfter(DateTime.now());
  }

  DateTime? get lastTime =>
      last == null ? null : DateTime.parse(last!['created_at'] as String).toLocal();
}

class ChatListRepo {
  static final _db = Supabase.instance.client;

  static Map<String, dynamic> _toJson(ChatPreview c) => {
        'id': c.info.id,
        'is_group': c.info.isGroup,
        'title': c.info.groupTitle,
        'photo': c.info.photoUrl,
        'members': c.info.members,
        'last': c.last,
        'unread': c.unread,
        'prefs': c.prefs,
        'other_read': c.otherReadAt?.toIso8601String(),
        'score': c.score,
      };

  static ChatPreview _fromJson(Map<String, dynamic> j) => (ChatPreview(
        ConvInfo(
          id: j['id'] as String,
          isGroup: j['is_group'] == true,
          groupTitle: j['title'] as String?,
          photoUrl: j['photo'] as String?,
          members: [for (final m in (j['members'] as List)) Map<String, dynamic>.from(m as Map)],
        ),
        j['last'] == null ? null : Map<String, dynamic>.from(j['last'] as Map),
        (j['unread'] as num?)?.toInt() ?? 0,
        Map<String, dynamic>.from((j['prefs'] ?? {}) as Map),
        j['other_read'] == null ? null : DateTime.parse(j['other_read'] as String),
      ))..score = (j['score'] as num?)?.toInt() ?? 0;

  /// Last list seen on this phone (shown instantly while the fresh one loads).
  static Future<List<ChatPreview>?> loadCached() async {
    final raw = await LocalCache.get('chats');
    if (raw is! List) return null;
    try {
      return [for (final j in raw) _fromJson(Map<String, dynamic>.from(j as Map))];
    } catch (_) {
      return null;
    }
  }

  static Future<List<ChatPreview>> load() async {
    final list = await _loadFresh();
    LocalCache.put('chats', [for (final c in list) _toJson(c)]);
    return list;
  }

  static Future<List<ChatPreview>> _loadFresh() async {
    final me = _db.auth.currentUser!.id;
    final mine = await _db.from('conversation_members').select('conversation_id, last_read_at').eq('user_id', me);
    final ids = <String>[for (final m in mine) m['conversation_id'] as String];
    if (ids.isEmpty) return [];
    final readAt = <String, DateTime>{
      for (final m in mine) m['conversation_id'] as String: DateTime.parse(m['last_read_at'] as String),
    };
    final prefsRows = await _db.from('conversation_prefs').select().eq('user_id', me);
    final prefsBy = <String, Map<String, dynamic>>{
      for (final p in prefsRows) p['conversation_id'] as String: Map<String, dynamic>.from(p),
    };
    final convs = await _db.from('conversations').select().inFilter('id', ids);
    final mem = await _db
        .from('conversation_members')
        .select('conversation_id, user_id, last_read_at, public_read_at, profiles(*)')
        .inFilter('conversation_id', ids);
    final msgs = await _db
        .from('messages')
        .select()
        .inFilter('conversation_id', ids)
        .order('created_at', ascending: false)
        .limit(400);

    final membersBy = <String, List<Map<String, dynamic>>>{};
    final otherRead = <String, DateTime>{};
    for (final r in mem) {
      final cid = r['conversation_id'] as String;
      membersBy.putIfAbsent(cid, () => []).add(Map<String, dynamic>.from(r['profiles'] as Map));
      if (r['user_id'] != me) otherRead[cid] = DateTime.parse((r['public_read_at'] ?? r['last_read_at']) as String);
    }
    final lastBy = <String, Map<String, dynamic>>{};
    final unreadBy = <String, int>{};
    final scoreBy = <String, int>{};
    for (final m in msgs) {
      final cid = m['conversation_id'] as String;
      scoreBy[cid] = (scoreBy[cid] ?? 0) + 1;
      lastBy.putIfAbsent(cid, () => Map<String, dynamic>.from(m));
      if (m['sender_id'] != me && DateTime.parse(m['created_at'] as String).isAfter(readAt[cid]!)) {
        unreadBy[cid] = (unreadBy[cid] ?? 0) + 1;
      }
    }
    final list = <ChatPreview>[
      for (final c in convs)
        ChatPreview(
          ConvInfo(
            id: c['id'] as String,
            isGroup: c['is_group'] == true,
            groupTitle: c['title'] as String?,
            photoUrl: c['photo_url'] as String?,
            members: membersBy[c['id']] ?? [],
          ),
          lastBy[c['id']],
          unreadBy[c['id']] ?? 0,
          prefsBy[c['id']] ?? {},
          otherRead[c['id']],
        )..score = scoreBy[c['id']] ?? 0,
    ];
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return ((b.last?['created_at'] ?? '') as String).compareTo((a.last?['created_at'] ?? '') as String);
    });
    return list;
  }

  static bool _marking = false;
  static bool _markAgain = false;

  /// Tells the server this phone has received everything addressed to me ("delivered").
  /// Calls that arrive while one is running are merged into one extra run, so none is lost.
  static Future<void> markDelivered() async {
    if (_marking) {
      _markAgain = true;
      return;
    }
    _marking = true;
    try {
      do {
        _markAgain = false;
        try {
          await _db.rpc('mark_delivered');
        } catch (_) {}
      } while (_markAgain);
    } finally {
      _marking = false;
    }
  }

  static Future<void> setPref(String convId, Map<String, dynamic> fields) async {
    final me = _db.auth.currentUser!.id;
    await _db
        .from('conversation_prefs')
        .upsert({'conversation_id': convId, 'user_id': me, ...fields}, onConflict: 'conversation_id,user_id');
  }

  static Future<void> setBlock(String targetId, {bool? blocked, bool? restricted}) async {
    final me = _db.auth.currentUser!.id;
    await _db.from('user_blocks').upsert({
      'user_id': me,
      'target_id': targetId,
      if (blocked != null) 'blocked': blocked,
      if (restricted != null) 'restricted': restricted,
    }, onConflict: 'user_id,target_id');
  }

  static Future<Map<String, Map<String, dynamic>>> myBlocks() async {
    final me = _db.auth.currentUser!.id;
    final rows = await _db.from('user_blocks').select().eq('user_id', me);
    return {for (final r in rows) r['target_id'] as String: Map<String, dynamic>.from(r)};
  }

  static Future<void> deleteForMe(String convId) async {
    final me = _db.auth.currentUser!.id;
    await _db.from('conversation_prefs').delete().eq('conversation_id', convId).eq('user_id', me);
    await _db.from('conversation_members').delete().eq('conversation_id', convId).eq('user_id', me);
  }
}
