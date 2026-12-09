import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/presence_service.dart';
import '../widgets/hud.dart';
import 'chat_screen.dart';
import 'new_group_screen.dart';
import 'settings_screen.dart';

final _db = Supabase.instance.client;

class ChatPreview {
  final ConvInfo info;
  final Map<String, dynamic>? last;
  final int unread;
  ChatPreview(this.info, this.last, this.unread);
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<ChatPreview> _chats = [];
  bool _loading = true;
  RealtimeChannel? _ch;
  String get _me => _db.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    _load();
    PresenceService.instance.addListener(_onPresence);
    _ch = _db
        .channel('home-feed')
        .onPostgresChanges(
            event: PostgresChangeEvent.all, schema: 'public', table: 'messages', callback: (_) => _load())
        .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'conversation_members',
            callback: (_) => _load())
        .subscribe();
  }

  void _onPresence() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    PresenceService.instance.removeListener(_onPresence);
    if (_ch != null) _db.removeChannel(_ch!);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final mine = await _db.from('conversation_members').select('conversation_id, last_read_at').eq('user_id', _me);
      final ids = <String>[for (final m in mine) m['conversation_id'] as String];
      final readAt = <String, DateTime>{
        for (final m in mine) m['conversation_id'] as String: DateTime.parse(m['last_read_at'] as String),
      };
      if (ids.isEmpty) {
        if (mounted) setState(() { _chats = []; _loading = false; });
        return;
      }
      final convs = await _db.from('conversations').select().inFilter('id', ids);
      final mem = await _db.from('conversation_members').select('conversation_id, profiles(*)').inFilter('conversation_id', ids);
      final msgs = await _db
          .from('messages')
          .select()
          .inFilter('conversation_id', ids)
          .order('created_at', ascending: false)
          .limit(400);

      final membersBy = <String, List<Map<String, dynamic>>>{};
      for (final r in mem) {
        membersBy.putIfAbsent(r['conversation_id'] as String, () => []).add(Map<String, dynamic>.from(r['profiles'] as Map));
      }
      final lastBy = <String, Map<String, dynamic>>{};
      final unreadBy = <String, int>{};
      for (final m in msgs) {
        final cid = m['conversation_id'] as String;
        lastBy.putIfAbsent(cid, () => Map<String, dynamic>.from(m));
        if (m['sender_id'] != _me && DateTime.parse(m['created_at'] as String).isAfter(readAt[cid]!)) {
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
              members: membersBy[c['id']] ?? [],
            ),
            lastBy[c['id']],
            unreadBy[c['id']] ?? 0,
          ),
      ]..sort((a, b) => ((b.last?['created_at'] ?? '') as String).compareTo((a.last?['created_at'] ?? '') as String));
      if (mounted) setState(() { _chats = list; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _subtitle(ChatPreview c) {
    final m = c.last;
    if (m == null) return t(context, 'sayHi');
    String body;
    if (m['deleted_at'] != null) {
      body = t(context, 'removed');
    } else if (m['kind'] == 'image') {
      body = t(context, 'photo');
    } else if (m['kind'] == 'voice') {
      body = t(context, 'voice');
    } else {
      body = m['body'] as String;
    }
    if (m['sender_id'] == _me) return '${t(context, 'you')}: $body';
    if (c.info.isGroup) {
      final n = c.info.member(m['sender_id'] as String)?['display_name'] ?? '';
      return '$n: $body';
    }
    return body;
  }

  String? _typingLabel(ChatPreview c) {
    if (c.info.isGroup) return null;
    final uid = c.info.other(_me)?['id'] as String?;
    if (uid == null) return null;
    final s = PresenceService.instance.stateOf(uid);
    if (s == null || s['typing'] != true) return null;
    final name = s['with_name'] as String?;
    return name != null
        ? t(context, 'typingWith').replaceAll('{n}', name)
        : t(context, 'typingWithAnother');
  }

  Future<void> _open(ConvInfo info) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(info: info)));
    _load();
  }

  void _newMenu() {
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.person_add_alt_1, color: HC.cyan),
            title: Text(t(context, 'newChat')),
            onTap: () async {
              Navigator.pop(ctx);
              await showSearch(context: context, delegate: _UserSearch(onOpen: _open));
              _load();
            },
          ),
          ListTile(
            leading: const Icon(Icons.group_add, color: HC.cyan),
            title: Text(t(context, 'newGroup')),
            onTap: () async {
              Navigator.pop(ctx);
              final id = await Navigator.push<String>(
                  context, MaterialPageRoute(builder: (_) => const NewGroupScreen()));
              if (id != null) _open(await ChatRepo.load(id));
            },
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = [
      for (final c in _chats)
        if (!c.info.isGroup && PresenceService.instance.isOnline(c.info.other(_me)?['id'] as String? ?? '')) c
    ];
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(t(context, 'chats').toUpperCase(),
            style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 3, color: HC.cyan)),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        backgroundColor: HC.cyan,
        foregroundColor: HC.onCyan,
        onPressed: _newMenu,
        child: const Icon(Icons.edit_outlined),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                children: [
                  if (active.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                      child: Text(t(context, 'activeNow'), style: const TextStyle(color: HC.dim)),
                    ),
                    SizedBox(
                      height: 84,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        children: [
                          for (final c in active)
                            GestureDetector(
                              onTap: () => _open(c.info),
                              child: Container(
                                width: 72,
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Column(children: [
                                  Avatar(
                                      url: c.info.avatar(_me),
                                      name: c.info.title(_me),
                                      radius: 26,
                                      online: true),
                                  const SizedBox(height: 4),
                                  Text(c.info.title(_me),
                                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                                ]),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const Divider(color: HC.border, height: 1),
                  ],
                  if (_chats.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(48),
                      child: Center(child: Text(t(context, 'noChats'), style: const TextStyle(color: HC.dim))),
                    ),
                  for (final c in _chats) _tile(c),
                  const SizedBox(height: 80),
                ],
              ),
            ),
    );
  }

  Widget _tile(ChatPreview c) {
    final typing = _typingLabel(c);
    final title = c.info.title(_me);
    final unread = c.unread > 0;
    final otherId = c.info.other(_me)?['id'] as String? ?? '';
    return ListTile(
      leading: c.info.isGroup
          ? CircleAvatar(radius: 26, backgroundColor: HC.border, child: const Icon(Icons.groups, color: HC.cyan))
          : Avatar(
              url: c.info.avatar(_me),
              name: title,
              radius: 26,
              online: PresenceService.instance.isOnline(otherId)),
      title: Text(title, style: TextStyle(fontWeight: unread ? FontWeight.w800 : FontWeight.w600)),
      subtitle: typing != null
          ? Text(typing, style: const TextStyle(color: HC.cyan, fontStyle: FontStyle.italic))
          : Text(_subtitle(c),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: unread ? HC.text : HC.dim, fontWeight: unread ? FontWeight.w600 : FontWeight.normal)),
      trailing: c.last == null
          ? null
          : Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(DateFormat.jm().format(DateTime.parse(c.last!['created_at'] as String).toLocal()),
                  style: const TextStyle(color: HC.dim, fontSize: 12)),
              if (unread)
                Container(
                  margin: const EdgeInsets.only(top: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: HC.cyan, borderRadius: BorderRadius.circular(10)),
                  child: Text(c.unread > 99 ? '99+' : '${c.unread}',
                      style: const TextStyle(color: HC.onCyan, fontSize: 12, fontWeight: FontWeight.bold)),
                ),
            ]),
      onTap: () => _open(c.info),
    );
  }
}

class _UserSearch extends SearchDelegate<void> {
  final Future<void> Function(ConvInfo) onOpen;
  _UserSearch({required this.onOpen});

  @override
  ThemeData appBarTheme(BuildContext context) {
    final base = Theme.of(context);
    return base.copyWith(
      scaffoldBackgroundColor: HC.bg,
      inputDecorationTheme: const InputDecorationTheme(border: InputBorder.none),
    );
  }

  @override
  String get searchFieldLabel => 'Search';

  @override
  List<Widget>? buildActions(BuildContext context) =>
      [IconButton(icon: const Icon(Icons.clear), onPressed: () => query = '')];

  @override
  Widget? buildLeading(BuildContext context) =>
      IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => close(context, null));

  @override
  Widget buildSuggestions(BuildContext context) => buildResults(context);

  @override
  Widget buildResults(BuildContext context) {
    if (query.trim().length < 2) {
      return Center(child: Text(t(context, 'typeTwo'), style: const TextStyle(color: HC.dim)));
    }
    final me = _db.auth.currentUser!.id;
    return FutureBuilder(
      future: _db.from('profiles').select().ilike('display_name', '%${query.trim()}%').neq('id', me).limit(30),
      builder: (context, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final users = snap.data as List;
        if (users.isEmpty) return Center(child: Text(t(context, 'noOne'), style: const TextStyle(color: HC.dim)));
        return ListView(
          children: [
            for (final u in users)
              ListTile(
                leading: Avatar(url: u['avatar_url'] as String?, name: u['display_name'] as String),
                title: Text(u['display_name'] as String),
                onTap: () async {
                  final conv = await _db.rpc('get_or_create_dm', params: {'other': u['id']});
                  final info = await ChatRepo.load(conv as String);
                  if (!context.mounted) return;
                  close(context, null);
                  await onOpen(info);
                },
              ),
          ],
        );
      },
    );
  }
}
