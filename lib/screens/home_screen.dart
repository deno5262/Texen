import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/presence_service.dart';
import 'chat_screen.dart';
import 'settings_screen.dart';

final _db = Supabase.instance.client;

class ChatPreview {
  final String conversationId;
  final Map<String, dynamic> other; // profile row of the other person
  final Map<String, dynamic>? last; // last message row
  ChatPreview(this.conversationId, this.other, this.last);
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

  @override
  void initState() {
    super.initState();
    _load();
    PresenceService.instance.addListener(_onPresence);
    // Refresh the list whenever any new message arrives (RLS limits it to my chats).
    _ch = _db
        .channel('home-messages')
        .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'messages',
            callback: (_) => _load())
        .subscribe();
  }

  void _onPresence() => mounted ? setState(() {}) : null;

  @override
  void dispose() {
    PresenceService.instance.removeListener(_onPresence);
    if (_ch != null) _db.removeChannel(_ch!);
    super.dispose();
  }

  Future<void> _load() async {
    final me = _db.auth.currentUser!.id;
    final mine = await _db.from('conversation_members').select('conversation_id').eq('user_id', me);
    final ids = (mine as List).map((e) => e['conversation_id'] as String).toList();
    if (ids.isEmpty) {
      if (mounted) setState(() { _chats = []; _loading = false; });
      return;
    }
    final others = await _db
        .from('conversation_members')
        .select('conversation_id, profiles(*)')
        .inFilter('conversation_id', ids)
        .neq('user_id', me);
    final msgs = await _db
        .from('messages')
        .select()
        .inFilter('conversation_id', ids)
        .order('created_at', ascending: false)
        .limit(300);
    final lastBy = <String, Map<String, dynamic>>{};
    for (final m in msgs as List) {
      lastBy.putIfAbsent(m['conversation_id'], () => m);
    }
    final list = (others as List)
        .map((o) => ChatPreview(o['conversation_id'], o['profiles'], lastBy[o['conversation_id']]))
        .toList()
      ..sort((a, b) => (b.last?['created_at'] ?? '').compareTo(a.last?['created_at'] ?? ''));
    if (mounted) setState(() { _chats = list; _loading = false; });
  }

  String _typingLabel(String userId) {
    final s = PresenceService.instance.stateOf(userId);
    if (s == null || s['typing'] != true) return '';
    final name = s['with_name'] as String?;
    return name != null ? 'Typing with $name…' : 'Typing with another…';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('TextGen', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          await showSearch(context: context, delegate: _UserSearch());
          _load();
        },
        child: const Icon(Icons.edit_outlined),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _chats.isEmpty
              ? const Center(child: Text('No chats yet. Tap ✏️ to start one.'))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    itemCount: _chats.length,
                    itemBuilder: (_, i) {
                      final c = _chats[i];
                      final uid = c.other['id'] as String;
                      final typing = _typingLabel(uid);
                      final online = PresenceService.instance.isOnline(uid);
                      final name = c.other['display_name'] as String;
                      return ListTile(
                        leading: Stack(children: [
                          CircleAvatar(radius: 26, child: Text(name.isNotEmpty ? name[0].toUpperCase() : '?')),
                          if (online)
                            const Positioned(right: 0, bottom: 0, child: CircleAvatar(radius: 7, backgroundColor: Colors.green)),
                        ]),
                        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: typing.isNotEmpty
                            ? Text(typing, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontStyle: FontStyle.italic))
                            : Text(c.last?['body'] ?? 'Say hi 👋', maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: c.last == null
                            ? null
                            : Text(DateFormat.jm().format(DateTime.parse(c.last!['created_at']).toLocal()),
                                style: Theme.of(context).textTheme.bodySmall),
                        onTap: () async {
                          await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(conversationId: c.conversationId, other: c.other)));
                          _load();
                        },
                      );
                    },
                  ),
                ),
    );
  }
}

class _UserSearch extends SearchDelegate<void> {
  @override
  String get searchFieldLabel => 'Search people by name';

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
    if (query.trim().length < 2) return const Center(child: Text('Type at least 2 letters'));
    final me = _db.auth.currentUser!.id;
    return FutureBuilder(
      future: _db.from('profiles').select().ilike('display_name', '%${query.trim()}%').neq('id', me).limit(30),
      builder: (context, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final users = snap.data as List;
        if (users.isEmpty) return const Center(child: Text('No one found'));
        return ListView(
          children: [
            for (final u in users)
              ListTile(
                leading: CircleAvatar(child: Text((u['display_name'] as String)[0].toUpperCase())),
                title: Text(u['display_name']),
                onTap: () async {
                  final conv = await _db.rpc('get_or_create_dm', params: {'other': u['id']});
                  if (!context.mounted) return;
                  close(context, null);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(conversationId: conv as String, other: Map<String, dynamic>.from(u))));
                },
              ),
          ],
        );
      },
    );
  }
}
