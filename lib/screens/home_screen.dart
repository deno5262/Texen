import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../call_log.dart';
import '../l10n.dart';
import '../models.dart';
import '../services/chat_list_repo.dart';
import '../services/fx.dart';
import '../services/avatar_cache.dart';
import '../services/errors.dart';
import '../services/local_cache.dart';
import '../services/lock_service.dart';
import 'lock_screens.dart';
import 'find_people_screen.dart';
import '../services/presence_service.dart';
import '../widgets/hud.dart';
import 'chat_screen.dart';
import 'new_group_screen.dart';
import 'settings_screen.dart';
import 'my_profile_screen.dart';
import 'profile_screens.dart';
import 'story_screens.dart';

final _db = Supabase.instance.client;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _tab = 0;
  List<ChatPreview> _chats = [];
  List<StoryGroup> _stories = [];
  Map<String, Map<String, dynamic>> _blocks = {};
  Map<String, dynamic>? _meProfile;
  List<Map<String, dynamic>> _people = [];
  bool _loading = true;
  String _query = '';
  final _searchCtl = TextEditingController();
  RealtimeChannel? _ch;
  String get _me => _db.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _showCached();
    _load();
    _loadExtras();
    _friendsAsked = true;
    _loadFriends();
    PresenceService.instance.addListener(_onPresence);
    LockService.instance.addListener(_onPresence);
    StoryUploader.instance.addListener(_uploaderChanged);
    _ch = _db
        .channel('home-feed')
        .onPostgresChanges(
            event: PostgresChangeEvent.all, schema: 'public', table: 'messages', callback: (_) => _load())
        .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'conversation_members',
            callback: (_) => _load())
        .onPostgresChanges(
            event: PostgresChangeEvent.all, schema: 'public', table: 'stories', callback: (_) => _loadExtras())
        .onPostgresChanges(
            event: PostgresChangeEvent.update, schema: 'public', table: 'profiles', callback: (_) => _loadExtras())
        .subscribe();
  }

  void _onPresence() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _load();
      _loadExtras();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PresenceService.instance.removeListener(_onPresence);
    LockService.instance.removeListener(_onPresence);
    StoryUploader.instance.removeListener(_uploaderChanged);
    if (_ch != null) _db.removeChannel(_ch!);
    _searchCtl.dispose();
    super.dispose();
  }

  /// Paint the last known lists immediately, then refresh from the server.
  Future<void> _showCached() async {
    final cached = await ChatListRepo.loadCached();
    final ex = await LocalCache.get('extras');
    if (!mounted) return;
    setState(() {
      if (cached != null && _chats.isEmpty) {
        _chats = cached;
        _loading = false;
      }
      if (ex is Map && _meProfile == null) {
        try {
          if (ex['me'] != null) _meProfile = Map<String, dynamic>.from(ex['me'] as Map);
          _people = [for (final p in (ex['people'] as List)) Map<String, dynamic>.from(p as Map)];
          _stories = [
            for (final g in (ex['stories'] as List))
              StoryGroup(Map<String, dynamic>.from(g['user'] as Map),
                  [for (final r in (g['stories'] as List)) Map<String, dynamic>.from(r as Map)])
          ];
          Nick.map = {for (final e in (ex['nicks'] as Map).entries) e.key as String: e.value as String};
        } catch (_) {}
      }
    });
  }

  Future<void> _load() async {
    ChatListRepo.markDelivered();
    try {
      final list = await ChatListRepo.load();
      if (mounted) setState(() { _chats = list; _loading = false; });
      AvatarCache.warm([for (final c in list) c.info.avatar(_me)]);
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _errShown = false;

  Future<void> _loadExtras() async {
    // every part loads on its own: one failing query must not hide stories or my profile
    Object? err;
    try {
      await Nick.load();
    } catch (e) {
      err = e;
    }
    try {
      final st = await StoryRepo.load();
      if (mounted) setState(() => _stories = st);
    } catch (e) {
      err = e;
    }
    try {
      final bl = await ChatListRepo.myBlocks();
      if (mounted) setState(() => _blocks = bl);
    } catch (e) {
      err = e;
    }
    try {
      final me = await _db.from('profiles').select().eq('id', _me).limit(1);
      if (me.isNotEmpty && mounted) setState(() => _meProfile = Map<String, dynamic>.from(me.first));
    } catch (e) {
      err = e;
    }
    try {
      final people = await _db.from('profiles').select().neq('id', _me).order('display_name').limit(300);
      if (mounted) setState(() => _people = [for (final p in people) Map<String, dynamic>.from(p)]);
    } catch (e) {
      err = e;
    }
    if (!mounted) return;
    try {
      LocalCache.put('extras', {
        'me': _meProfile,
        'people': _people,
        'stories': [for (final g in _stories) {'user': g.user, 'stories': g.stories}],
        'nicks': Nick.map,
      });
    } catch (_) {}
    if (err != null && !_errShown) {
      _errShown = true;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(context, err!))));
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
    } else if (CallLog.isCall(m['body'])) {
      final cl = CallLog.parse(m['body'] as String);
      body = '📞 ${cl.video ? t(context, 'videoCall') : t(context, 'voiceCall')}';
    } else {
      body = m['body'] as String;
    }
    if (m['sender_id'] == _me) return '${t(context, 'you')}: $body';
    if (c.info.isGroup) {
      final n = Nick.of(c.info.member(m['sender_id'] as String));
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
    if (s['conv'] == c.info.id) return t(context, 'typingDots');
    final name = s['with_name'] as String?;
    return name != null
        ? t(context, 'typingWith').replaceAll('{n}', name)
        : t(context, 'typingWithAnother');
  }

  Future<void> _open(ConvInfo info) async {
    ChatListRepo.setPref(info.id, {'marked_unread': false}).catchError((_) {});
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(info: info)));
    _load();
  }

  Future<void> _openUser(Map<String, dynamic> u) async {
    // already chatting: open at once from the list we have (no server round-trip)
    for (final c in _chats) {
      if (c.info.isGroup) continue;
      if (c.info.other(_me)?['id'] == u['id']) {
        _open(c.info);
        return;
      }
    }
    try {
      final conv = await _db.rpc('get_or_create_dm', params: {'other': u['id']});
      final info = await ChatRepo.load(conv as String);
      if (mounted) await _open(info);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'failed'))));
    }
  }

  Future<void> _findPeople() async {
    final p = await Navigator.push<Map<String, dynamic>>(
        context, MaterialPageRoute(builder: (_) => const FindPeopleScreen()));
    if (p != null) _openUser(p);
  }

  Future<void> _fabMenu() async {
    await showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(Icons.person_add_alt_1, color: HC.cyan),
            title: Text(t(context, 'addFriend')),
            subtitle: Text(t(context, 'findDesc'), style: TextStyle(color: HC.dim, fontSize: 12)),
            onTap: () {
              Navigator.pop(ctx);
              _findPeople();
            },
          ),
          ListTile(
            leading: Icon(Icons.group_add_outlined, color: HC.cyan),
            title: Text(t(context, 'newGroup')),
            onTap: () {
              Navigator.pop(ctx);
              _newGroup();
            },
          ),
        ]),
      ),
    );
  }

  Future<void> _newGroup({String? preselected}) async {
    final id = await Navigator.push<String>(
        context, MaterialPageRoute(builder: (_) => NewGroupScreen(preselected: preselected)));
    if (id != null) _open(await ChatRepo.load(id));
  }

  Future<void> _openMyProfile() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const MyProfileScreen()));
    _loadExtras();
  }

  // ---------- stories ----------
  Future<void> _addStory() async {
    final pick = await showModalBottomSheet<List<Object>>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(Icons.photo_camera_outlined, color: HC.cyan),
            title: Text(t(context, 'takePhoto')),
            onTap: () => Navigator.pop(ctx, [ImageSource.camera, false]),
          ),
          ListTile(
            leading: Icon(Icons.photo_library_outlined, color: HC.cyan),
            title: Text(t(context, 'pickPhoto')),
            onTap: () => Navigator.pop(ctx, [ImageSource.gallery, false]),
          ),
          ListTile(
            leading: Icon(Icons.videocam_outlined, color: HC.cyan),
            title: Text(t(context, 'recordVideo')),
            onTap: () => Navigator.pop(ctx, [ImageSource.camera, true]),
          ),
          ListTile(
            leading: Icon(Icons.video_library_outlined, color: HC.cyan),
            title: Text(t(context, 'pickVideo')),
            onTap: () => Navigator.pop(ctx, [ImageSource.gallery, true]),
          ),
        ]),
      ),
    );
    if (pick == null) return;
    final isVideo = pick[1] as bool;
    XFile? x;
    try {
      x = await StoryRepo.pickMedia(pick[0] as ImageSource, isVideo);
    } catch (_) {}
    if (x == null || !mounted) return;
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => StoryComposeScreen(file: x!, video: isVideo)),
    );
    if (!mounted || ok != true) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'storyUploading'))));
  }

  void _uploaderChanged() {
    final u = StoryUploader.instance;
    if (!mounted) return;
    setState(() {});
    if (!u.busy && u.justDone) {
      u.justDone = false;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'storyPosted'))));
      _loadExtras();
    } else if (!u.busy && u.lastError != null) {
      final e = u.lastError!;
      u.lastError = null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${t(context, 'failed')}: $e')));
    }
  }

  Future<void> _viewStory(int index) async {
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => StoryViewer(groups: _stories, start: index)));
    if (mounted) setState(() {});
    _loadExtras();
  }

  // ---------- long-press options ----------
  Future<void> _options(ChatPreview c) async {
    Fx.tap();
    final other = c.info.other(_me);
    final otherId = other?['id'] as String?;
    final blk = otherId == null ? null : _blocks[otherId];
    final blocked = blk?['blocked'] == true;
    final restricted = blk?['restricted'] == true;
    final name = c.info.title(_me);

    Widget item(IconData icon, String label, VoidCallback onTap, {Color? color}) => ListTile(
          leading: Icon(icon, color: color ?? HC.cyan),
          title: Text(label, style: TextStyle(color: color)),
          onTap: () {
            Navigator.pop(context);
            onTap();
          },
        );

    await showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(children: [
                Avatar(url: c.info.avatar(_me), name: name, radius: 22, group: c.info.isGroup),
                const SizedBox(width: 12),
                Expanded(child: Text(name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
              ]),
            ),
            Divider(color: HC.border),
            item(c.pinned ? Icons.push_pin : Icons.push_pin_outlined, t(context, c.pinned ? 'unpin' : 'pin'), () async {
              await ChatListRepo.setPref(c.info.id, {'pinned': !c.pinned});
              _load();
            }),
            item(c.archived ? Icons.unarchive_outlined : Icons.archive_outlined,
                t(context, c.archived ? 'unarchive' : 'archive'), () async {
              await ChatListRepo.setPref(c.info.id, {'archived': !c.archived});
              _load();
            }),
            item(LockService.instance.isLocked(c.info.id) ? Icons.lock_open : Icons.lock_outline,
                t(context, LockService.instance.isLocked(c.info.id) ? 'unlockChat' : 'lockChat'), () async {
              final lock = LockService.instance;
              if (!await ensurePin(context)) return;
              if (lock.isLocked(c.info.id) && !lock.sessionOpen && !await askPin(context)) return;
              await lock.setLocked(c.info.id, !lock.isLocked(c.info.id));
            }),
            item(Icons.visibility_off_outlined, t(context, 'hideChat'), () async {
              if (!await ensurePin(context)) return;
              await LockService.instance.setHidden(c.info.id, true);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'hiddenDone'))));
              }
            }),
            item(c.muted ? Icons.notifications_active_outlined : Icons.notifications_off_outlined,
                t(context, c.muted ? 'unmute' : 'mute'), () async {
              if (c.muted) {
                await ChatListRepo.setPref(c.info.id, {'muted_until': null});
                _load();
              } else {
                _muteSheet(c);
              }
            }),
            if (!c.info.isGroup && otherId != null)
              item(Icons.group_add_outlined, t(context, 'createGroupWith').replaceAll('{n}', name),
                  () => _newGroup(preselected: otherId)),
            item(Icons.mark_chat_unread_outlined, t(context, 'markUnread'), () async {
              await ChatListRepo.setPref(c.info.id, {'marked_unread': true});
              _load();
            }),
            if (!c.info.isGroup && otherId != null) ...[
              item(Icons.visibility_off_outlined, t(context, restricted ? 'unrestrict' : 'restrict'), () async {
                await ChatListRepo.setPref(c.info.id, {});
                await ChatListRepo.setBlock(otherId, restricted: !restricted);
                _loadExtras();
              }),
              item(Icons.block, t(context, blocked ? 'unblock' : 'block'), () async {
                await ChatListRepo.setBlock(otherId, blocked: !blocked);
                _loadExtras();
              }, color: HC.red),
            ],
            item(Icons.delete_outline, t(context, 'delete'), () => _confirmDelete(c), color: HC.red),
          ]),
        ),
      ),
    );
  }

  Future<void> _muteSheet(ChatPreview c) async {
    final choice = await showModalBottomSheet<Duration?>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(t(context, 'muteFor'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          ListTile(title: Text(t(context, 'mute1h')), onTap: () => Navigator.pop(ctx, const Duration(hours: 1))),
          ListTile(title: Text(t(context, 'mute8h')), onTap: () => Navigator.pop(ctx, const Duration(hours: 8))),
          ListTile(title: Text(t(context, 'mute24h')), onTap: () => Navigator.pop(ctx, const Duration(hours: 24))),
          ListTile(title: Text(t(context, 'muteForever')), onTap: () => Navigator.pop(ctx, const Duration(days: 36500))),
        ]),
      ),
    );
    if (choice == null) return;
    await ChatListRepo.setPref(
        c.info.id, {'muted_until': DateTime.now().toUtc().add(choice).toIso8601String()});
    _load();
  }

  Future<void> _confirmDelete(ChatPreview c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        title: Text(t(context, 'deleteChat')),
        content: Text(t(context, 'deleteChatDesc')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t(context, 'cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(t(context, 'delete'), style: TextStyle(color: HC.red))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ChatListRepo.deleteForMe(c.info.id);
    } catch (_) {}
    _load();
  }

  // ---------- build ----------
  @override
  Widget build(BuildContext context) {
    final pages = [_chatsTab(), _peopleTab(), _menuTab()];
    return Scaffold(
      body: SafeArea(bottom: false, child: IndexedStack(index: _tab, children: pages)),
      floatingActionButton: _tab == 0
          ? FloatingActionButton(
              backgroundColor: HC.cyan,
              foregroundColor: HC.onCyan,
              onPressed: _fabMenu,
              child: const Icon(Icons.person_add_alt_1),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        backgroundColor: HC.panel,
        indicatorColor: HC.cyan.withOpacity(0.25),
        selectedIndex: _tab,
        onDestinationSelected: (i) {
          Fx.tap();
          setState(() => _tab = i);
        },
        destinations: [
          NavigationDestination(
              icon: Badge(
                  isLabelVisible: _chats.any((c) => c.unread > 0 && !c.archived),
                  child: const Icon(Icons.chat_bubble_outline)),
              selectedIcon: Icon(Icons.chat_bubble, color: HC.cyan),
              label: t(context, 'chats')),
          NavigationDestination(
              icon: const Icon(Icons.people_outline),
              selectedIcon: Icon(Icons.people, color: HC.cyan),
              label: t(context, 'people')),
          NavigationDestination(
              icon: const Icon(Icons.menu), selectedIcon: Icon(Icons.menu, color: HC.cyan), label: t(context, 'menu')),
        ],
      ),
    );
  }

  Widget _header(String title, {List<Widget> actions = const []}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 4),
      child: Row(children: [
        GestureDetector(
          onTap: _openMyProfile,
          child: Avatar(
              url: _meProfile?['avatar_url'] as String?,
              name: (_meProfile?['display_name'] as String?) ?? '?',
              radius: 18),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(title, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
        ),
        ...actions,
      ]),
    );
  }

  bool _isHidden(ChatPreview c) => LockService.instance.hasPin && LockService.instance.isHidden(c.info.id);

  Widget _chatsTab() {
    final q = _query.trim().toLowerCase();
    final visible = [
      for (final c in _chats)
        if (!c.archived && !_isHidden(c) && (q.isEmpty || c.info.title(_me).toLowerCase().contains(q))) c
    ];
    final archivedCount = _chats.where((c) => c.archived && !_isHidden(c)).length;
    final peopleMatches = q.length < 2
        ? <Map<String, dynamic>>[]
        : [
            for (final p in _people)
              if (_relation(p['id'] as String) == 'friend' &&
                  (p['display_name'] as String).toLowerCase().contains(q) &&
                  !_chats.any((c) => !c.info.isGroup && c.info.other(_me)?['id'] == p['id']))
                p
          ];
    return Column(children: [
      _header(t(context, 'chats'), actions: [
        IconButton(
          icon: const Icon(Icons.edit_square),
          onPressed: () => setState(() => _tab = 1),
        ),
      ]),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
        child: HudField(
          controller: _searchCtl,
          hint: t(context, 'search'),
          pill: true,
          prefix: Icon(Icons.search, color: HC.dim),
          onChanged: (v) {
            final lock = LockService.instance;
            if (lock.hasPin && v.length == lock.pinLen && lock.verify(v)) {
              _searchCtl.clear();
              lock.unlock();
              setState(() => _query = '');
              Navigator.push(context, MaterialPageRoute(builder: (_) => const HiddenChatsScreen()));
              return;
            }
            setState(() => _query = v);
          },
        ),
      ),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: () async {
                  await _load();
                  await _loadExtras();
                },
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    if (q.isEmpty) _storiesRow(),
                    if (archivedCount > 0 && q.isEmpty)
                      ListTile(
                        leading: CircleAvatar(
                            radius: 26, backgroundColor: HC.panel2, child: Icon(Icons.archive_outlined, color: HC.dim)),
                        title: Text('${t(context, 'archived')} ($archivedCount)'),
                        onTap: () async {
                          await Navigator.push(
                              context, MaterialPageRoute(builder: (_) => ArchivedScreen(onOpen: _open)));
                          _load();
                        },
                      ),
                    if (visible.isEmpty && peopleMatches.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(48),
                        child: Center(
                            child: Text(t(context, q.isEmpty ? 'noChats' : 'noResults'),
                                style: TextStyle(color: HC.dim))),
                      ),
                    for (final c in visible) _tile(c),
                    if (peopleMatches.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Text(t(context, 'people'), style: TextStyle(color: HC.dim)),
                      ),
                      for (final p in peopleMatches)
                        ListTile(
                          leading: Avatar(url: p['avatar_url'] as String?, name: p['display_name'] as String, radius: 26),
                          title: Text(Nick.of(p)),
                          onTap: () => _openUser(p),
                        ),
                    ],
                    const SizedBox(height: 80),
                  ],
                ),
              ),
      ),
    ]);
  }

  Widget _storyCards() {
    final myIndex = _stories.indexWhere((g) => g.userId == _me);
    final close = <String, int>{};
    for (final c in _chats) {
      if (c.info.isGroup) continue;
      final o = c.info.other(_me);
      if (o != null) close[o['id'] as String] = c.score;
    }
    final idx = [
      for (var i = 0; i < _stories.length; i++)
        if (_stories[i].userId != _me) i
    ]..sort((a, b) {
        final ua = _stories[a].seen ? 1 : 0, ub = _stories[b].seen ? 1 : 0;
        if (ua != ub) return ua - ub;
        return (close[_stories[b].userId] ?? 0).compareTo(close[_stories[a].userId] ?? 0);
      });
    Widget card({
      required VoidCallback onTap,
      required Widget bg,
      required String label,
      Widget? top,
      Widget? center,
    }) =>
        GestureDetector(
          onTap: onTap,
          child: Container(
            width: 112,
            margin: const EdgeInsets.only(right: 8),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: HC.border)),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: Stack(fit: StackFit.expand, children: [
                bg,
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.center, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0xCC000000)]),
                  ),
                ),
                if (top != null) Positioned(left: 8, top: 8, child: top),
                if (center != null) Positioned(left: 0, right: 0, bottom: 34, child: Center(child: center)),
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 8,
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
                ),
              ]),
            ),
          ),
        );

    Widget thumb(StoryGroup g) {
      final cover = g.cover;
      if (cover == null || g.coverIsVideo) {
        return Container(
          decoration: BoxDecoration(gradient: LinearGradient(colors: [HC.panel2, HC.panel])),
          child: g.coverIsVideo ? const Center(child: Icon(Icons.play_circle_outline, color: Colors.white70, size: 40)) : null,
        );
      }
      return Image.network(StoryRepo.url(cover),
          fit: BoxFit.cover, cacheWidth: 360, errorBuilder: (_, __, ___) => Container(color: HC.panel2));
    }

    final busy = StoryUploader.instance.busy;
    final myLabel = busy
        ? '${((StoryUploader.instance.progress ?? 0) * 100).round()}%'
        : (myIndex >= 0 ? t(context, 'yourStory') : t(context, 'createStory'));
    final plus = GestureDetector(
      onTap: _addStory,
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(shape: BoxShape.circle, color: HC.cyan, border: Border.all(color: HC.bg, width: 3)),
        child: Icon(Icons.add, color: HC.onCyan, size: 22),
      ),
    );
    return SizedBox(
      height: 196,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        children: [
          card(
            onTap: myIndex >= 0 ? () => _viewStory(myIndex) : _addStory,
            bg: myIndex >= 0
                ? thumb(_stories[myIndex])
                : Container(
                    color: HC.panel2,
                    alignment: Alignment.topCenter,
                    padding: const EdgeInsets.only(top: 22),
                    child: Avatar(url: _meProfile?['avatar_url'] as String?, name: (_meProfile?['display_name'] as String?) ?? '?', radius: 34),
                  ),
            label: myLabel,
            center: plus,
            top: busy
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white))
                : null,
          ),
          for (final i in idx)
            card(
              onTap: () => _viewStory(i),
              bg: thumb(_stories[i]),
              label: Nick.of(_stories[i].user),
              top: Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: _stories[i].seen ? Colors.white54 : HC.cyan, width: 2.5),
                ),
                child: Avatar(
                    url: _stories[i].user['avatar_url'] as String?,
                    name: (_stories[i].user['display_name'] as String?) ?? '?',
                    radius: 14),
              ),
            ),
        ],
      ),
    );
  }

  Widget _storiesRow() {
    final myIndex = _stories.indexWhere((g) => g.userId == _me);
    final myNote = _meProfile != null && noteActive(_meProfile!) ? _meProfile!['note'] as String : null;
    final byId = <String, Map<String, dynamic>>{for (final p in _people) p['id'] as String: p};
    // closeness = how much we talk (recent message count in our 1-to-1 chat)
    final close = <String, int>{};
    final hiddenDm = <String>{};
    for (final c in _chats) {
      if (c.info.isGroup) continue;
      final o = c.info.other(_me);
      if (o == null) continue;
      final id = o['id'] as String;
      close[id] = c.score;
      byId.putIfAbsent(id, () => o);
      if (_isHidden(c)) hiddenDm.add(id);
    }
    int byClose(String a, String b) => (close[b] ?? 0).compareTo(close[a] ?? 0);
    final holders = <String>{};
    for (final g in _stories) {
      if (g.userId != _me) {
        holders.add(g.userId);
        byId.putIfAbsent(g.userId, () => g.user);
      }
    }
    for (final p in _people) {
      if (noteActive(p) && p['id'] != _me) holders.add(p['id'] as String);
    }
    final order = holders.toList()..sort(byClose);
    final active = <String>[
      for (final id in close.keys)
        if (!holders.contains(id) && !hiddenDm.contains(id) && PresenceService.instance.isOnline(id)) id
    ]..sort(byClose);
    order.addAll(active);
    return SizedBox(
      height: 148,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          // me: profile photo with "+" (story) and my note bubble on top
          _storyItem(
            label: StoryUploader.instance.busy
                ? '${((StoryUploader.instance.progress ?? 0) * 100).round()}%'
                : (myIndex >= 0 ? t(context, 'yourStory') : t(context, 'addStory')),
            onTap: myIndex >= 0 ? () => _viewStory(myIndex) : _addStory,
            child: _withProgress(_bubbleAvatar(
              _meProfile,
              ring: myIndex >= 0,
              note: myNote,
              notePlaceholder: true,
              onNoteTap: () async {
                if (myNote == null) {
                  if (await editMyNote(context)) _loadExtras();
                } else if (await showNoteSheet(context, _meProfile!)) {
                  _loadExtras();
                }
              },
              onPlus: _addStory,
            )),
          ),
          for (final id in order)
            if (byId[id] != null)
              _storyItem(
                label: Nick.of(byId[id]),
                onTap: () {
                  final si = _stories.indexWhere((g) => g.userId == id);
                  if (si >= 0) {
                    _viewStory(si);
                  } else {
                    _openUser(byId[id]!);
                  }
                },
                child: _bubbleAvatar(
                  byId[id],
                  ring: _stories.any((g) => g.userId == id),
                  note: noteActive(byId[id]!) ? byId[id]!['note'] as String : null,
                  online: PresenceService.instance.isOnline(id),
                  onNoteTap: () => showNoteSheet(context, byId[id]!),
                ),
              ),
        ],
      ),
    );
  }

  Widget _bubbleAvatar(
    Map<String, dynamic>? p, {
    bool ring = false,
    String? note,
    bool notePlaceholder = false,
    bool online = false,
    VoidCallback? onNoteTap,
    VoidCallback? onPlus,
  }) {
    final avatar = Avatar(
        url: p?['avatar_url'] as String?,
        name: (p?['display_name'] as String?) ?? '?',
        radius: 27,
        online: online);
    return SizedBox(
      width: 76,
      height: 112,
      child: Stack(clipBehavior: Clip.none, alignment: Alignment.bottomCenter, children: [
      Positioned(
        bottom: 0,
        left: 0,
        right: 0,
        child: Center(
          child: ring
              ? Container(
                  padding: const EdgeInsets.all(2.5),
                  decoration: BoxDecoration(shape: BoxShape.circle, color: HC.cyan),
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(shape: BoxShape.circle, color: HC.bg),
                    child: avatar,
                  ),
                )
              : avatar,
        ),
      ),
      if (note != null || notePlaceholder)
        Positioned(
          bottom: 48,
          child: GestureDetector(
            onTap: onNoteTap,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 84),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: note != null ? HC.cyan : HC.panel,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: note != null ? HC.cyan : HC.border),
              ),
              child: Text(note ?? '+ note',
                  maxLines: 3,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10, color: note != null ? HC.onCyan : HC.dim, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      if (onPlus != null)
        Positioned(
          right: 8,
          bottom: 0,
          child: GestureDetector(
            onTap: onPlus,
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: HC.cyan,
                border: Border.all(color: HC.bg, width: 2),
              ),
              child: Icon(Icons.add, size: 15, color: HC.onCyan),
            ),
          ),
        ),
    ]),
    );
  }

  Widget _withProgress(Widget child) {
    final p = StoryUploader.instance.progress;
    if (p == null) return child;
    return Stack(alignment: Alignment.center, children: [
      child,
      Positioned(
        bottom: 0,
        child: SizedBox(
          width: 64,
          height: 64,
          child: CircularProgressIndicator(value: p <= 0 ? null : p, strokeWidth: 4, color: HC.cyan, backgroundColor: HC.panel2),
        ),
      ),
    ]);
  }

  Widget _storyItem({required String label, required VoidCallback onTap, VoidCallback? onLongPress, required Widget child}) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        width: 76,
        padding: const EdgeInsets.fromLTRB(0, 2, 0, 4),
        child: Column(children: [
          SizedBox(height: 112, child: Center(child: child)),
          const SizedBox(height: 6),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }

  Widget _chatLeading(ChatPreview c, String title, String otherId) {
    final avatar = Avatar(
        url: c.info.avatar(_me),
        name: title,
        radius: 26,
        group: c.info.isGroup,
        online: !c.info.isGroup && PresenceService.instance.isOnline(otherId));
    if (c.info.isGroup) return avatar;
    final gi = otherId.isEmpty ? -1 : _stories.indexWhere((g) => g.userId == otherId);
    final unseen = gi >= 0 && !_stories[gi].seen;
    Widget core = avatar;
    if (gi >= 0) {
      core = Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: unseen ? HC.cyan : HC.dim.withOpacity(0.55), width: 2.5),
        ),
        child: avatar,
      );
    }
    final showPlus = _friendsReady && otherId.isNotEmpty && _relation(otherId) == null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // first tap on a ring with an unseen story shows the story; after that it opens the chat
      onTap: unseen ? () => _viewStory(gi) : () => _open(c.info),
      child: SizedBox(
        width: 62,
        height: 62,
        child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
          core,
          if (showPlus)
            Positioned(
              right: -4,
              top: -4,
              child: GestureDetector(
                onTap: () => _sendRequest(otherId),
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(shape: BoxShape.circle, color: HC.cyan, border: Border.all(color: HC.bg, width: 2)),
                  child: Icon(Icons.add, size: 14, color: HC.onCyan),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _tile(ChatPreview c) {
    final typing = _typingLabel(c);
    final title = c.info.title(_me);
    final unread = c.unread > 0 || c.markedUnread;
    final otherId = c.info.other(_me)?['id'] as String? ?? '';
    final lastMine = c.last != null && c.last!['sender_id'] == _me;
    final seen = lastMine && !c.info.isGroup && c.otherReadAt != null && c.last != null &&
        !c.otherReadAt!.isBefore(DateTime.parse(c.last!['created_at'] as String));
    final locked = LockService.instance.hasPin && LockService.instance.isLocked(c.info.id);
    return ListTile(
      leading: _chatLeading(c, title, otherId),
      title: Row(children: [
        Flexible(
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: unread ? FontWeight.w800 : FontWeight.w600)),
        ),
        if (locked) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(Icons.lock, size: 13, color: HC.cyan)),
        if (c.pinned) Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.push_pin, size: 13, color: HC.dim)),
        if (c.muted)
          Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.notifications_off, size: 13, color: HC.dim)),
      ]),
      subtitle: locked
          ? Text(t(context, 'chatLocked'), style: TextStyle(color: HC.dim, fontStyle: FontStyle.italic))
          : typing != null
          ? Text(typing, style: TextStyle(color: HC.cyan, fontStyle: FontStyle.italic))
          : Text(
              '${_subtitle(c)}${c.last == null ? '' : ' · ${DateFormat.jm().format(c.lastTime!)}'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: unread ? HC.text : HC.dim, fontWeight: unread ? FontWeight.w600 : FontWeight.normal)),
      trailing: unread
          ? Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(color: HC.cyan, shape: BoxShape.circle),
            )
          : (seen
              ? Avatar(
                  url: c.info.avatar(_me),
                  name: title,
                  radius: 8)
              : null),
      onTap: () => _open(c.info),
      onLongPress: () => _options(c),
    );
  }

  // ---------- friends ----------
  List<Map<String, dynamic>> _everyone = [];
  List<Map<String, dynamic>> _friendRows = [];
  bool _friendsAsked = false;
  bool _friendsReady = false;

  Future<void> _loadFriends() async {
    try {
      final db = Supabase.instance.client;
      final fr = await db.from('friendships').select();
      final ids = <String>{};
      for (final r in fr) {
        ids.add(r['requester'] as String);
        ids.add(r['addressee'] as String);
      }
      final people = await db.from('profiles').select('id, display_name, avatar_url, bio').neq('id', _me).limit(300);
      if (!mounted) return;
      setState(() {
        _friendsReady = true;
        _friendRows = [for (final r in fr) Map<String, dynamic>.from(r)];
        _everyone = [for (final r in people) Map<String, dynamic>.from(r)];
      });
    } catch (_) {}
  }

  /// 'friend' | 'sent' | 'received' | null
  String? _relation(String id) {
    for (final r in _friendRows) {
      final other = r['requester'] == _me ? r['addressee'] : r['requester'];
      if (other != id) continue;
      if (r['status'] == 'accepted') return 'friend';
      return r['requester'] == _me ? 'sent' : 'received';
    }
    return null;
  }

  Future<void> _sendRequest(String id) async {
    try {
      await Supabase.instance.client.from('friendships').insert({'requester': _me, 'addressee': id});
    } catch (_) {}
    _loadFriends();
  }

  Future<void> _answerRequest(String id, bool accept) async {
    final db = Supabase.instance.client;
    try {
      if (accept) {
        await db.from('friendships').update({'status': 'accepted'}).eq('requester', id).eq('addressee', _me);
      } else {
        await db.from('friendships').delete().eq('requester', id).eq('addressee', _me);
      }
    } catch (_) {}
    _loadFriends();
  }

  Future<void> _cancelRequest(String id) async {
    try {
      await Supabase.instance.client.from('friendships').delete().eq('requester', _me).eq('addressee', id);
    } catch (_) {}
    _loadFriends();
  }

  Widget _personTile(Map<String, dynamic> p) {
    final id = p['id'] as String;
    final rel = _relation(id);
    final online = PresenceService.instance.isOnline(id);
    Widget? trailing;
    if (rel == 'friend') {
      trailing = IconButton(icon: Icon(Icons.chat_bubble_outline, color: HC.cyan), onPressed: () => _openUser(p));
    } else if (rel == 'sent') {
      trailing = TextButton(onPressed: () => _cancelRequest(id), child: Text(t(context, 'requested')));
    } else if (rel == 'received') {
      trailing = Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(icon: Icon(Icons.check_circle, color: HC.green), onPressed: () => _answerRequest(id, true)),
        IconButton(icon: Icon(Icons.cancel_outlined, color: HC.red), onPressed: () => _answerRequest(id, false)),
      ]);
    } else {
      trailing = IconButton(
        icon: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(shape: BoxShape.circle, color: HC.cyan),
          child: Icon(Icons.add, size: 18, color: HC.onCyan),
        ),
        tooltip: t(context, 'addFriend'),
        onPressed: () => _sendRequest(id),
      );
    }
    return ListTile(
      leading: Avatar(url: p['avatar_url'] as String?, name: (p['display_name'] as String?) ?? '?', radius: 26, online: online),
      title: Text(Nick.of(p)),
      subtitle: Text(
          rel == 'received'
              ? t(context, 'wantsToBeFriend')
              : (online ? t(context, 'online') : t(context, 'offline')),
          style: TextStyle(color: rel == 'received' ? HC.cyan : (online ? HC.green : HC.dim), fontSize: 12)),
      trailing: trailing,
      onTap: () => _openUser(p),
    );
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(text, style: TextStyle(color: HC.dim, fontWeight: FontWeight.w600, fontSize: 13)),
      );

  Widget _peopleTab() {
    if (!_friendsAsked) {
      _friendsAsked = true;
      _loadFriends();
    }
    int cmp(Map<String, dynamic> a, Map<String, dynamic> b) {
      final ao = PresenceService.instance.isOnline(a['id'] as String) ? 0 : 1;
      final bo = PresenceService.instance.isOnline(b['id'] as String) ? 0 : 1;
      if (ao != bo) return ao - bo;
      return ((a['display_name'] as String?) ?? '').compareTo((b['display_name'] as String?) ?? '');
    }

    final requests = _everyone.where((p) => _relation(p['id'] as String) == 'received').toList()..sort(cmp);
    final friends = _everyone.where((p) => _relation(p['id'] as String) == 'friend').toList()..sort(cmp);
    final others = _everyone.where((p) {
      final r = _relation(p['id'] as String);
      return r == null || r == 'sent';
    }).toList()
      ..sort(cmp);
    return Column(children: [
      _header(t(context, 'people'), actions: [
        IconButton(icon: const Icon(Icons.person_add_alt_1), onPressed: _findPeople),
      ]),
      Expanded(
        child: RefreshIndicator(
          color: HC.cyan,
          onRefresh: _loadFriends,
          child: ListView(children: [
            _storyCards(),
            ListTile(
              leading: CircleAvatar(radius: 26, backgroundColor: HC.panel2, child: Icon(Icons.search, color: HC.cyan)),
              title: Text(t(context, 'addFriend')),
              subtitle: Text(t(context, 'findDesc'), style: TextStyle(color: HC.dim, fontSize: 12)),
              onTap: _findPeople,
            ),
            Divider(color: HC.border),
            if (requests.isNotEmpty) ...[
              _sectionTitle('${t(context, 'friendRequests')} (${requests.length})'),
              for (final p in requests) _personTile(p),
            ],
            if (friends.isNotEmpty) ...[
              _sectionTitle(t(context, 'friends')),
              for (final p in friends) _personTile(p),
            ],
            if (others.isNotEmpty) ...[
              _sectionTitle(t(context, 'peopleYouMayKnow')),
              for (final p in others) _personTile(p),
            ],
            if (_everyone.isEmpty)
              Padding(
                padding: const EdgeInsets.all(40),
                child: Center(child: Text(t(context, 'noOne'), style: TextStyle(color: HC.dim))),
              ),
          ]),
        ),
      ),
    ]);
  }

  Widget _menuTab() {
    final blockedUsers = [
      for (final e in _blocks.entries)
        if (e.value['blocked'] == true) e.key
    ];
    return Column(children: [
      _header(t(context, 'menu')),
      Expanded(
        child: ListView(children: [
          ListTile(
            leading: Avatar(
                url: _meProfile?['avatar_url'] as String?,
                name: (_meProfile?['display_name'] as String?) ?? '?',
                radius: 26),
            title: Text((_meProfile?['display_name'] as String?) ?? '',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            subtitle: Text(t(context, 'editProfile'), style: TextStyle(color: HC.dim)),
            onTap: _openMyProfile,
          ),
          Divider(color: HC.border),
          ListTile(
            leading: Icon(Icons.settings_outlined, color: HC.cyan),
            title: Text(t(context, 'settings')),
            onTap: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
              _loadExtras();
            },
          ),
          ListTile(
            leading: Icon(Icons.visibility_off_outlined, color: HC.cyan),
            title: Text(t(context, 'hiddenChats')),
            subtitle: Text(t(context, 'hiddenMenuDesc'), style: TextStyle(color: HC.dim, fontSize: 12)),
            onTap: () async {
              if (!await ensurePin(context)) return;
              if (!mounted) return;
              await Navigator.push(context, MaterialPageRoute(builder: (_) => const HiddenChatsScreen()));
              _load();
            },
          ),
          ListTile(
            leading: Icon(Icons.lock_outline, color: HC.cyan),
            title: Text(t(context, 'chatLock')),
            onTap: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => const LockSettingsScreen()));
              if (mounted) setState(() {});
            },
          ),
          ListTile(
            leading: Icon(Icons.archive_outlined, color: HC.cyan),
            title: Text(t(context, 'archived')),
            onTap: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => ArchivedScreen(onOpen: _open)));
              _load();
            },
          ),
          ListTile(
            leading: Icon(Icons.group_add_outlined, color: HC.cyan),
            title: Text(t(context, 'newGroup')),
            onTap: () => _newGroup(),
          ),
          if (blockedUsers.isNotEmpty) ...[
            Divider(color: HC.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(t(context, 'youBlocked'), style: TextStyle(color: HC.dim)),
            ),
            for (final id in blockedUsers)
              Builder(builder: (_) {
                final p = _people.where((x) => x['id'] == id).firstOrNull;
                if (p == null) return const SizedBox.shrink();
                return ListTile(
                  leading: Avatar(url: p['avatar_url'] as String?, name: p['display_name'] as String),
                  title: Text(Nick.of(p)),
                  trailing: TextButton(
                    onPressed: () async {
                      await ChatListRepo.setBlock(id, blocked: false);
                      _loadExtras();
                    },
                    child: Text(t(context, 'unblock')),
                  ),
                );
              }),
          ],
        ]),
      ),
    ]);
  }
}

class ArchivedScreen extends StatefulWidget {
  final Future<void> Function(ConvInfo) onOpen;
  const ArchivedScreen({super.key, required this.onOpen});
  @override
  State<ArchivedScreen> createState() => _ArchivedScreenState();
}

class _ArchivedScreenState extends State<ArchivedScreen> {
  List<ChatPreview> _list = [];
  bool _loading = true;
  String get _me => _db.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final all = await ChatListRepo.load();
      if (mounted) setState(() { _list = all.where((c) => c.archived && !(LockService.instance.hasPin && LockService.instance.isHidden(c.info.id))).toList(); _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0, title: Text(t(context, 'archived'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _list.isEmpty
              ? Center(child: Text(t(context, 'noChats'), style: TextStyle(color: HC.dim)))
              : ListView(children: [
                  for (final c in _list)
                    ListTile(
                      leading: Avatar(url: c.info.avatar(_me), name: c.info.title(_me), radius: 26, group: c.info.isGroup),
                      title: Text(c.info.title(_me)),
                      trailing: IconButton(
                        icon: Icon(Icons.unarchive_outlined, color: HC.cyan),
                        tooltip: t(context, 'unarchive'),
                        onPressed: () async {
                          await ChatListRepo.setPref(c.info.id, {'archived': false});
                          _load();
                        },
                      ),
                      onTap: () async {
                        await widget.onOpen(c.info);
                        _load();
                      },
                    ),
                ]),
    );
  }
}
