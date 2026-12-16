import 'dart:math' as math;
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'image_editor_screen.dart';
import 'attach_preview_screen.dart';
import 'file_viewer_screen.dart';
import 'gallery_picker_screen.dart';
import 'package:path_provider/path_provider.dart';
import 'package:intl/intl.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/fx.dart';
import '../services/local_cache.dart';
import '../services/chat_list_repo.dart';
import '../services/media_service.dart';
import '../services/push_service.dart';
import '../services/presence_service.dart';
import '../call_log.dart';
import '../services/call_service.dart';
import '../services/outbox.dart';
import '../widgets/grow_button.dart';
import '../widgets/hud.dart';
import '../services/lock_service.dart';
import '../services/streak_service.dart';
import '../services/template_service.dart';
import '../services/translate_service.dart';
import '../widgets/translator_sheet.dart';
import 'templates_screen.dart';
import 'chat_info_screen.dart';
import 'chat_search_screen.dart';
import 'lock_screens.dart';
import 'profile_screens.dart';

final _db = Supabase.instance.client;

/// Opens a chat; hidden/locked chats ask for the PIN first.
class ChatScreen extends StatefulWidget {
  final ConvInfo info;
  final bool preUnlocked;
  const ChatScreen({super.key, required this.info, this.preUnlocked = false});
  @override
  State<ChatScreen> createState() => _ChatGateState();
}

class _ChatGateState extends State<ChatScreen> {
  final _lock = LockService.instance;

  int? _passedEpoch;

  @override
  void initState() {
    super.initState();
    _lock.addListener(_changed);
  }

  @override
  void dispose() {
    _lock.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final protectedChat = _lock.isProtected(widget.info.id);
    // A chat that is only hidden and was opened from the hidden screen has already passed the PIN.
    if (widget.preUnlocked && _passedEpoch == null) _passedEpoch = _lock.lockEpoch;
    final passed = !protectedChat || _lock.sessionOpen || _passedEpoch == _lock.lockEpoch;
    if (passed) return ChatBody(info: widget.info);
    final me = _db.auth.currentUser?.id ?? '';
    return Scaffold(
      appBar: AppBar(title: Text(widget.info.title(me)), backgroundColor: Colors.transparent),
      body: SafeArea(
        child: Column(children: [
          const SizedBox(height: 14),
          Avatar(url: widget.info.avatar(me), name: widget.info.title(me), radius: 38, group: widget.info.isGroup),
          Expanded(
            child: PinPad(
              title: t(context, 'chatLocked'),
              autoLen: _lock.pinLen,
              onBio: _lock.useBio
                  ? () {
                      _passedEpoch = _lock.lockEpoch;
                      _lock.unlock();
                    }
                  : null,
              onSubmit: (pin) async {
                if (_lock.verify(pin)) {
                  _passedEpoch = _lock.lockEpoch;
                  _lock.unlock();
                  return true;
                }
                return false;
              },
            ),
          ),
        ]),
      ),
    );
  }
}

class ChatBody extends StatefulWidget {
  final ConvInfo info;
  const ChatBody({super.key, required this.info});
  @override
  State<ChatBody> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatBody> {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  StreamSubscription? _outSub;
  final List<double> _amps = [];
  StreamSubscription? _ampSub;
  final _scroll = ScrollController();
  final List<Map<String, dynamic>> _messages = []; // newest first
  Map<String, List<Map<String, dynamic>>> _reactions = {};

  RealtimeChannel? _msgCh;
  Timer? _poll;
  RealtimeChannel? _typingCh;
  RealtimeChannel? _reactCh;
  Timer? _stopTyping;
  Timer? _expTimer;
  bool _rrOff = false; // read receipts off for this chat
  bool _tyOff = false; // typing indicator off for this chat
  final Map<String, Timer> _typers = {};
  final Map<String, String> _typerNames = {};
  bool _shareName = false;
  bool _loadingOlder = false;
  bool _hasMore = true;

  Set<String> _hidden = {};
  String? _pinnedId;
  TrSettings _tr = TrSettings();
  final Map<String, String> _trCache = {};
  final Set<String> _trAsked = {};
  int _streak = 0;
  MsgTemplate? _tplPick;
  Map<String, dynamic>? _pinnedMsg;
  Map<String, DateTime> _reads = {};
  String? _selectedId;
  bool _iBlocked = false;
  RealtimeChannel? _extraCh;

  Map<String, dynamic>? _replyTo;
  Map<String, dynamic>? _editing;

  // voice
  final AudioRecorder _recorder = AudioRecorder();
  bool _recording = false;
  int _recSecs = 0;
  Timer? _recTimer;
  final AudioPlayer _player = AudioPlayer();
  String? _playingId;
  bool _isPlaying = false;
  Duration _pos = Duration.zero;
  Duration _dur = Duration.zero;

  String get _me => _db.auth.currentUser!.id;
  ConvInfo get _info => widget.info;
  String get _myName => (_info.member(_me)?['display_name'] as String?) ?? '';

  @override
  void initState() {
    super.initState();
    _loadTr();
    _loadPrivacy();
    // messages of a disappearing chat vanish from the screen as soon as their time is up
    _expTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && _messages.any(_expired)) setState(() {});
    });
    _outSub = Outbox.sent.listen((row) {
      if (!mounted || row['conversation_id'] != _info.id) return;
      final i = _messages.indexWhere((x) => x['id'] == row['id']);
      setState(() {
        if (i >= 0) {
          _messages[i] = row;
        } else {
          _messages.insert(0, row);
        }
      });
    });
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels >= _scroll.position.maxScrollExtent - 300) {
        _loadOlder();
      }
    });
    _player.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _isPlaying = s == PlayerState.playing);
    });
    _player.onPositionChanged.listen((p) {
      if (mounted) setState(() => _pos = p);
    });
    _player.onDurationChanged.listen((d) {
      if (mounted) setState(() => _dur = d);
    });
    _player.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _playingId = null;
          _isPlaying = false;
          _pos = Duration.zero;
        });
      }
    });
    PresenceService.instance.addListener(_refresh);
    PushService.activeConversationId = widget.info.id;
    _showCachedMessages();
    _init();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _snack(String key) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, key))));
  }

  Future<void> _showCachedMessages() async {
    final raw = await LocalCache.get('msgs_${_info.id}');
    if (raw is! List || !mounted || _messages.isNotEmpty) return;
    setState(() {
      _messages.addAll([for (final r in raw) Map<String, dynamic>.from(r as Map)]);
      for (final p in Outbox.forConv(_info.id).reversed) {
        if (!_messages.any((x) => x['id'] == p['id'])) _messages.insert(0, p);
      }
    });
  }

  Future<void> _init() async {
    await _loadPrivacy(); // read-receipt switch must be known before the first mark-as-read
    await _loadMessages();
    try {
      final prof = await _db.from('profiles').select('show_typing_name').eq('id', _me).single();
      _shareName = prof['show_typing_name'] == true;
    } catch (_) {}
    await _loadReactions();
    await _loadExtras();
    _markRead();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _sync());
    _extraCh = _db
        .channel('extras:${_info.id}')
        .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'pinned_messages',
            filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq, column: 'conversation_id', value: _info.id),
            callback: (_) => _loadExtras())
        .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'conversation_members',
            filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq, column: 'conversation_id', value: _info.id),
            callback: (_) => _loadExtras())
        .subscribe();

    final filter = PostgresChangeFilter(
        type: PostgresChangeFilterType.eq, column: 'conversation_id', value: _info.id);
    _msgCh = _db
        .channel('msgs:${_info.id}')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'messages',
          filter: filter,
          callback: (p) {
            final m = Map<String, dynamic>.from(p.newRecord);
            final fresh = _addMessage(m);
            if (fresh && m['sender_id'] != _me) {
              Fx.receive();
              _markRead();
            } else if (!fresh) {
              _sync();
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'messages',
          filter: filter,
          callback: (p) {
            final m = Map<String, dynamic>.from(p.newRecord);
            final i = _messages.indexWhere((x) => x['id'] == m['id']);
            if (i >= 0 && mounted) setState(() => _messages[i] = m);
          },
        )
        .subscribe();

    _reactCh = _db
        .channel('reacts:${_info.id}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'message_reactions',
          filter: filter,
          callback: (_) => _loadReactions(),
        )
        .subscribe();

    _typingCh = _db.channel('typing:${_info.id}');
    _typingCh!
        .onBroadcast(
            event: 'typing',
            callback: (payload) {
              final uid = payload['user_id'] as String?;
              if (uid == null || uid == _me || !mounted) return;
              _typers[uid]?.cancel();
              if (payload['typing'] == true) {
                if (!_typerNames.containsKey(uid)) Fx.tap(); // soft tick when someone starts typing
                setState(() => _typerNames[uid] = (payload['name'] as String?) ?? '');
                _typers[uid] = Timer(const Duration(seconds: 4), () {
                  if (mounted) setState(() => _typerNames.remove(uid));
                });
              } else {
                setState(() => _typerNames.remove(uid));
              }
            })
        .subscribe();
  }

  Future<void> _loadMessages() async {
    try {
      final rows = await _db
          .from('messages')
          .select()
          .eq('conversation_id', _info.id)
          .order('created_at', ascending: false)
          .limit(60);
      if (!mounted) return;
      setState(() {
        _messages
          ..clear()
          ..addAll([for (final r in rows) Map<String, dynamic>.from(r)]);
        _hasMore = rows.length >= 60;
        for (final p in Outbox.forConv(_info.id).reversed) {
          if (!_messages.any((x) => x['id'] == p['id'])) _messages.insert(0, p);
        }
      });
      LocalCache.put('msgs_${_info.id}', [for (final m in _messages.take(60)) if (m['_pending'] != true) m]);
    } catch (_) {}
  }

  String _sig(Map<String, dynamic> m) =>
      '${m['body']}|${m['delivered_at']}|${m['seen_at']}|${m['deleted_at']}|${m['edited_at']}';

  /// Safety net next to realtime: every few seconds re-reads the newest messages and read receipts,
  /// so delivered / seen / deleted / new messages show up even if a realtime event is missed.
  Future<void> _sync() async {
    if (!mounted) return;
    try {
      final rows = await _db
          .from('messages')
          .select()
          .eq('conversation_id', _info.id)
          .order('created_at', ascending: false)
          .limit(40);
      if (!mounted) return;
      var changed = false;
      var gotOthers = false;
      for (final r in rows.reversed) {
        final m = Map<String, dynamic>.from(r);
        final i = _messages.indexWhere((x) => x['id'] == m['id']);
        if (i >= 0) {
          if (_sig(_messages[i]) != _sig(m)) {
            _messages[i] = m;
            changed = true;
          }
        } else if (_messages.isEmpty ||
            DateTime.parse(m['created_at'] as String).isAfter(DateTime.parse(_messages.first['created_at'] as String))) {
          _messages.insert(0, m);
          changed = true;
          if (m['sender_id'] != _me) gotOthers = true;
        }
      }
      if (gotOthers) {
        Fx.receive();
        _markRead();
      }
      final r = await _db
          .from('conversation_members')
          .select('user_id, last_read_at, public_read_at')
          .eq('conversation_id', _info.id)
          .neq('user_id', _me);
      final reads = {for (final x in r) x['user_id'] as String: DateTime.parse((x['public_read_at'] ?? x['last_read_at']) as String).toLocal()};
      if (reads.toString() != _reads.toString()) {
        _reads = reads;
        changed = true;
      }
      if (changed && mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMore || _messages.isEmpty) return;
    _loadingOlder = true;
    try {
      final rows = await _db
          .from('messages')
          .select()
          .eq('conversation_id', _info.id)
          .lt('created_at', _messages.last['created_at'] as String)
          .order('created_at', ascending: false)
          .limit(50);
      if (mounted) {
        setState(() {
          _messages.addAll([for (final r in rows) Map<String, dynamic>.from(r)]);
          _hasMore = rows.length >= 50;
        });
      }
    } catch (_) {}
    _loadingOlder = false;
  }

  Future<void> _loadReactions() async {
    try {
      final rows = await _db.from('message_reactions').select().eq('conversation_id', _info.id);
      final map = <String, List<Map<String, dynamic>>>{};
      for (final r in rows) {
        map.putIfAbsent(r['message_id'] as String, () => []).add(Map<String, dynamic>.from(r));
      }
      if (mounted) setState(() => _reactions = map);
    } catch (_) {}
  }

  bool _addMessage(Map<String, dynamic> m) {
    if (_messages.any((x) => x['id'] == m['id'])) return false;
    if (mounted) setState(() => _messages.insert(0, m));
    return true;
  }

  Future<void> _markRead() async {
    ChatListRepo.markDelivered();
    final now = DateTime.now().toUtc().toIso8601String();
    try {
      await _db
          .from('conversation_members')
          .update({'last_read_at': now, if (!_rrOff) 'public_read_at': now}) // with read receipts off, others never see "seen"
          .eq('conversation_id', _info.id)
          .eq('user_id', _me);
      if (!_info.isGroup && !_rrOff) {
        await _db
            .from('messages')
            .update({'seen_at': now})
            .eq('conversation_id', _info.id)
            .neq('sender_id', _me)
            .isFilter('seen_at', null);
      }
    } catch (_) {}
  }

  // ---------- typing ----------
  void _onChanged(String text) {
    setState(() {});
    if (_tyOff) return;
    final typing = text.isNotEmpty;
    _typingCh?.sendBroadcastMessage(
        event: 'typing', payload: {'user_id': _me, 'name': _myName, 'typing': typing});
    PresenceService.instance.setTyping(typing, partnerName: _info.title(_me), convId: _info.id, shareName: _shareName);
    _stopTyping?.cancel();
    if (typing) {
      _stopTyping = Timer(const Duration(seconds: 3), () {
        _typingCh?.sendBroadcastMessage(
            event: 'typing', payload: {'user_id': _me, 'name': _myName, 'typing': false});
        PresenceService.instance.setTyping(false, shareName: _shareName);
      });
    }
  }

  /// Three bouncing dots under the last message, like Messenger.
  Widget _typingBubble() {
    final other = _info.isGroup ? null : _info.other(_me);
    final first = _typerNames.keys.isEmpty ? null : _info.member(_typerNames.keys.first);
    final who = other ?? first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 4, 0, 6),
      child: Row(children: [
        Avatar(url: who?['avatar_url'] as String?, name: (who?['display_name'] as String?) ?? '?', radius: 12),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(color: HC.panel2, borderRadius: BorderRadius.circular(18)),
          child: const TypingDots(),
        ),
      ]),
    );
  }

  String _status() {
    if (_info.isGroup) return '${_info.members.length} ${t(context, 'members')}';
    final other = _info.other(_me)?['id'] as String?;
    final s = other == null ? null : PresenceService.instance.stateOf(other);
    if (s == null) return t(context, 'offline');
    if (s['typing'] == true) {
      if (s['conv'] == _info.id) return t(context, 'typingDots'); // typing to me
      final name = s['with_name'] as String?;
      return name != null
          ? t(context, 'typingWith').replaceAll('{n}', name)
          : t(context, 'typingWithAnother');
    }
    return t(context, 'online');
  }

  // ---------- sending ----------
  Future<void> _insert(Map<String, dynamic> fields) async {
    Fx.send();
    // shown at once as "Sending…"; the Outbox sends it now, or later when the internet is back
    final row = <String, dynamic>{
      'id': Outbox.newId(),
      'conversation_id': _info.id,
      'sender_id': _me,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      ...fields,
    };
    if (mounted) setState(() => _messages.insert(0, {...row, '_pending': true}));
    await Outbox.add(row);
  }

  Future<void> _loadTr() async {
    final st = await Translate.load(_info.id);
    if (mounted) setState(() => _tr = st);
    if (!Templates.loaded) Templates.load();
    Streak.load(_info.id).then((n) {
      if (mounted) setState(() => _streak = n);
    });
    final remote = await Translate.loadRemote(_info.id);
    if (remote != null && mounted) setState(() => _tr = remote);
  }

  /// Translate one incoming message into the language I read (cached).
  Future<void> _translateMsg(Map<String, dynamic> m) async {
    final id = '${m['id']}';
    if (_tr.showLang.isEmpty || _trCache.containsKey('$id|${_tr.showLang}')) return;
    final out = await Translate.text(m['body'] as String, _tr.showLang, fromBanglish: _tr.banglishRead);
    if (out != null && mounted) setState(() => _trCache['$id|${_tr.showLang}'] = out);
  }

  Future<String?> _checkTranslation(String original, String translated) {
    final c = TextEditingController(text: translated);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        title: Text(t(ctx, 'trCheck')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(original, style: TextStyle(color: HC.dim)),
            const SizedBox(height: 10),
            TextField(controller: c, maxLines: null, autofocus: true),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t(ctx, 'cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim().isEmpty ? translated : c.text.trim()),
              child: Text(t(ctx, 'trSendBtn'))),
        ],
      ),
    );
  }

  /// The last few messages, so the translator understands short or unclear lines.
  String _ctx() {
    final out = <String>[];
    for (final m in _messages) {
      if (m['kind'] == 'text' && !CallLog.isCall(m['body']) && m['deleted_at'] == null) {
        out.add('${m['sender_id'] == _me ? 'Me' : 'Them'}: ${m['body_orig'] ?? m['body']}');
        if (out.length >= 4) break;
      }
    }
    return out.reversed.join('\n');
  }

  Future<void> _translatorFor(Map<String, dynamic> m) async {
    if (_tr.showLang.isEmpty) {
      final v = await pickLanguage(context, t(context, 'trShowFirst'), '', allowOff: false);
      if (v == null || v.isEmpty) return;
      _tr.showLang = v;
      _tr.enabled = true;
      await Translate.save(_info.id, _tr);
      if (mounted) setState(() {});
    }
    if (!mounted) return;
    await showTranslatorSheet(context, _tr.copy(), (st) async {
      st.enabled = true;
      if (mounted) setState(() => _tr = st.copy());
      await Translate.save(_info.id, st);
    }, onTranslateThis: () => _translateMsg(m));
  }

  Future<void> _editSent(Map<String, dynamic> m) async {
    final c = TextEditingController(text: m['body'] as String);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        title: Text(t(ctx, 'trSentAs')),
        content: TextField(controller: c, autofocus: true, maxLines: null),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t(ctx, 'cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: Text(t(ctx, 'trEditSent'))),
        ],
      ),
    );
    if (v == null || v.isEmpty || v == m['body']) return;
    try {
      await _db.from('messages').update({'body': v, 'edited_at': DateTime.now().toUtc().toIso8601String()}).eq('id', m['id']);
      if (mounted) setState(() => m['body'] = v);
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _pickTemplate() async {
    if (!Templates.loaded) await Templates.load();
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(t(ctx, 'tplPick'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          if (Templates.list.isEmpty)
            Padding(padding: const EdgeInsets.all(12), child: Text(t(ctx, 'tplEmpty'), style: TextStyle(color: HC.dim))),
          if (_tplPick != null)
            ListTile(
              leading: Icon(Icons.block, color: HC.dim),
              title: Text(t(ctx, 'tplNone')),
              onTap: () {
                setState(() => _tplPick = null);
                Navigator.pop(ctx);
              },
            ),
          for (final tp in Templates.list)
            ListTile(
              leading: Icon(Icons.auto_awesome, color: _tplPick == tp ? HC.cyan : HC.dim),
              title: Text(tp.name),
              subtitle: Text(tp.apply('…')),
              onTap: () {
                setState(() => _tplPick = tp);
                Navigator.pop(ctx);
                _snack(t(context, 'tplPicked'));
              },
            ),
          ListTile(
            leading: Icon(Icons.settings_outlined, color: HC.cyan),
            title: Text(t(ctx, 'tplManage')),
            onTap: () async {
              Navigator.pop(ctx);
              await Navigator.push(context, MaterialPageRoute(builder: (_) => const TemplatesScreen()));
            },
          ),
        ]),
      ),
    );
  }

  Future<void> _openInfo() async {
    final r = await Navigator.push<String>(
        context, MaterialPageRoute(builder: (_) => ChatInfoScreen(info: _info, onGroupTools: _showInfo)));
    final st = await Translate.load(_info.id);
    if (mounted) setState(() => _tr = st);
    _loadPrivacy();
    if (!mounted) return;
    if (r != null && r.startsWith('open:')) {
      // a new group was made from the info page: go straight into it
      final info = await ChatRepo.load(r.substring(5));
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => ChatScreen(info: info)));
    } else if (r == 'deleted') {
      Navigator.pop(context);
    } else if (r == 'search') {
      final hit = await Navigator.push<Map<String, dynamic>>(
          context, MaterialPageRoute(builder: (_) => ChatSearchScreen(info: _info)));
      if (hit != null) _jumpTo(hit);
    }
  }

  Future<void> _sendText() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final editing = _editing;
    final reply = _replyTo;
    _input.clear();
    setState(() {
      _editing = null;
      _replyTo = null;
    });
    _onChanged('');
    if (editing != null) {
      Fx.send();
      try {
        await _db
            .from('messages')
            .update({'body': text, 'edited_at': DateTime.now().toUtc().toIso8601String()}).eq('id', editing['id']);
      } catch (_) {
        _snack('failed');
      }
      return;
    }
    // translation first (only the words), then the template symbols are wrapped around both versions
    String? translated;
    if (_tr.enabled && _tr.auto && _tr.sendLang.isNotEmpty) {
      translated = await Translate.text(text, _tr.sendLang, fromBanglish: _tr.banglishSend);
      // let me check (and fix) the translation before it goes
      if (translated != null && _tr.preview && mounted) {
        final edited = await _checkTranslation(text, translated);
        if (edited == null) {
          // cancelled: give the text back
          if (mounted) {
            _input.text = text;
            _onChanged(text);
          }
          return;
        }
        translated = edited;
      }
    }
    if (!Templates.loaded) await Templates.load();
    final tpl = _tplPick ?? (Templates.auto ? Templates.forText(text) : null);
    if (_tplPick != null && mounted) setState(() => _tplPick = null);
    final shownText = tpl == null ? text : tpl.apply(text);
    final wireText = translated == null ? shownText : (tpl == null ? translated : tpl.apply(translated));
    await _insert({
      'kind': 'text',
      'body': wireText,
      if (translated != null) 'body_orig': shownText,
      if (reply != null) 'reply_to': reply['id'],
    });
  }

  void _call(bool video) {
    final o = _info.other(_me);
    if (o == null) return;
    CallService.instance.startCall(
      peerId: o['id'] as String,
      peerName: Nick.of(o),
      peerAvatar: o['avatar_url'] as String?,
      convId: _info.id,
      video: video,
    );
  }

  Future<void> _sendEmoji(String emoji, double scale) =>
      _insert({'kind': 'text', 'body': emoji, if (scale > 1.05) 'scale': scale});

  static const _trayEmojis = [
    '😀', '😂', '🥰', '😍', '😘', '😎', '🤔', '😮', '😢', '😭', '😡', '🥳',
    '👍', '👏', '🙏', '💪', '❤️', '🔥', '🎉', '💯', '👀', '😴', '🤣', '😅',
  ];

  void _emojiTray() {
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(t(context, 'emojiHold'), style: TextStyle(color: HC.dim, fontSize: 12)),
            const SizedBox(height: 10),
            Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
              for (final e in _trayEmojis)
                GrowEmojiButton(
                  emoji: e,
                  baseSize: 44,
                  onSend: (sc) {
                    Navigator.pop(ctx);
                    _sendEmoji(e, sc);
                  },
                  child: Padding(padding: const EdgeInsets.all(4), child: Text(e, style: const TextStyle(fontSize: 30))),
                ),
            ]),
          ]),
        ),
      ),
    );
  }

  /// Attach menu, like WhatsApp: a grid of choices.
  void _attach() {
    Widget item(IconData i, Color c, String label, VoidCallback onTap) => InkWell(
          onTap: () {
            Navigator.pop(context);
            onTap();
          },
          borderRadius: BorderRadius.circular(14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(shape: BoxShape.circle, color: c.withOpacity(0.15), border: Border.all(color: c.withOpacity(0.5))),
              child: Icon(i, color: c),
            ),
            const SizedBox(height: 6),
            Text(label, textAlign: TextAlign.center, maxLines: 2, style: const TextStyle(fontSize: 12)),
          ]),
        );
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
          child: GridView.count(
            shrinkWrap: true,
            crossAxisCount: 4,
            mainAxisSpacing: 16,
            crossAxisSpacing: 8,
            childAspectRatio: 0.85,
            children: [
              item(Icons.photo_library_outlined, const Color(0xFF4DA3FF), t(ctx, 'attGallery'), () => _pickGallery()),
              item(Icons.photo_camera_outlined, const Color(0xFFFF4D6D), t(ctx, 'attCamera'), _cameraMenu),
              item(Icons.description_outlined, const Color(0xFFA070FF), t(ctx, 'attDoc'), _docMenu),
              item(Icons.folder_outlined, const Color(0xFFFFB020), t(ctx, 'attFile'), () => _pickAndPreview(FileType.any)),
              item(Icons.headphones, const Color(0xFFFF7A00), t(ctx, 'attAudio'), () => _pickAndPreview(FileType.audio)),
              item(Icons.poll_outlined, const Color(0xFF30D158), t(ctx, 'attPoll'), _makePoll),
            ],
          ),
        ),
      ),
    );
  }

  void _cameraMenu() {
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(Icons.photo_camera_outlined, color: HC.cyan),
            title: Text(t(ctx, 'camPhoto')),
            onTap: () {
              Navigator.pop(ctx);
              _sendImage(camera: true);
            },
          ),
          ListTile(
            leading: Icon(Icons.videocam_outlined, color: HC.cyan),
            title: Text(t(ctx, 'camVideo')),
            onTap: () {
              Navigator.pop(ctx);
              _recordVideo();
            },
          ),
        ]),
      ),
    );
  }

  Future<void> _recordVideo() async {
    try {
      final x = await ImagePicker().pickVideo(source: ImageSource.camera);
      if (x == null) return;
      await _previewAndSend(File(x.path), 'VID_${DateTime.now().millisecondsSinceEpoch}.mp4');
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _sendImage({bool camera = false}) async {
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.camera);
      if (x == null) return;
      await _editAndSendPhoto(await x.readAsBytes());
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _editAndSendPhoto(Uint8List raw) async {
    if (!mounted) return;
    final edited = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => ImageEditorScreen(bytes: raw)));
    if (edited == null) return;
    await _sendImageBytes(edited);
  }

  String _eta(Map<String, dynamic> m) {
    final t0 = m['_t0'] as int?;
    final p = (m['_progress'] as double?) ?? 0.0;
    if (t0 == null || p < 0.03) return '';
    final el = (DateTime.now().millisecondsSinceEpoch - t0) / 1000.0;
    final left = (el * (1 - p) / p).ceil();
    final txt = left >= 60 ? '${left ~/ 60}m ${left % 60}s' : '${left}s';
    return ' · $txt ${t(context, 'upLeft')}';
  }

  /// Shows the photo in the chat at once with a progress ring, % and time left; swaps to the real message when done.
  Future<void> _sendImageBytes(Uint8List bytes) async {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final path = '${_info.id}/$stamp.jpg';
    final tmpId = 'up_$stamp';
    final cancel = UploadCancel();
    if (mounted) {
      setState(() => _messages.insert(0, {
            'id': tmpId,
            'conversation_id': _info.id,
            'sender_id': _me,
            'kind': 'image',
            'body': '📷 Photo',
            'created_at': DateTime.now().toUtc().toIso8601String(),
            '_pending': true,
            '_uploading': true,
            '_progress': 0.0,
            '_cancel': cancel,
            '_local': bytes,
            '_t0': DateTime.now().millisecondsSinceEpoch,
          }));
    }
    bool ok = false;
    try {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/up_$stamp.jpg');
      await f.writeAsBytes(bytes);
      var last = 0.0;
      ok = await Media.uploadFile('chat-media', path, f, 'image/jpeg', cancel: cancel, onProgress: (p) {
        if (p - last < 0.01 && p < 1) return;
        last = p;
        final i = _messages.indexWhere((m) => m['id'] == tmpId);
        if (i >= 0 && mounted) setState(() => _messages[i]['_progress'] = p);
      });
      try {
        await f.delete();
      } catch (_) {}
    } catch (e) {
      ok = false;
      _snackRaw('${t(context, 'failed')} ($e)');
    }
    if (ok) {
      if (_sentImgs.length > 30) _sentImgs.remove(_sentImgs.keys.first);
      _sentImgs[path] = bytes; // shown straight from memory, no second download
      await _insert({'kind': 'image', 'body': '📷 Photo', 'media_url': path});
    }
    if (mounted) setState(() => _messages.removeWhere((m) => m['id'] == tmpId));
  }

  void _snackRaw(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  static const _mimes = {
    'pdf': 'application/pdf', 'zip': 'application/zip', 'apk': 'application/vnd.android.package-archive',
    'mp4': 'video/mp4', 'mkv': 'video/x-matroska', 'mov': 'video/quicktime', '3gp': 'video/3gpp', 'webm': 'video/webm',
    'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'webp': 'image/webp', 'gif': 'image/gif',
    'mp3': 'audio/mpeg', 'm4a': 'audio/mp4', 'txt': 'text/plain', 'doc': 'application/msword',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls': 'application/vnd.ms-excel', 'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt': 'application/vnd.ms-powerpoint', 'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  };

  Future<List<File>> _openGallery() async {
    final r = await Navigator.push<List<File>>(context, MaterialPageRoute(builder: (_) => const GalleryPickerScreen()));
    return r ?? <File>[];
  }

  bool _isVideoFile(String name) => const {'mp4', 'mkv', 'mov', '3gp', 'webm', 'm4v', 'avi'}.contains(fileExt(name));

  /// Gallery: photos AND videos, several at once. Photos open the editor, videos open the trim preview.
  Future<void> _pickGallery() async {
    try {
      final list = await _openGallery();
      for (final f in list) {
        if (!mounted) return;
        final name = f.path.split('/').last;
        if (_isVideoFile(name)) {
          await _previewAndSend(f, name);
        } else {
          await _editAndSendPhoto(await f.readAsBytes());
        }
      }
    } catch (_) {
      _snack('failed');
    }
  }

  /// "Document" menu, like WhatsApp: documents, gallery (original quality), scan, audio.
  void _docMenu() {
    Widget row(IconData i, String title, String sub, VoidCallback onTap) => ListTile(
          leading: Icon(i, color: HC.cyan, size: 28),
          title: Text(title, style: const TextStyle(fontSize: 17)),
          subtitle: Text(sub, style: TextStyle(color: HC.dim, fontSize: 13)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
          onTap: () {
            Navigator.pop(context);
            onTap();
          },
        );
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 8),
          row(Icons.dns_outlined, t(ctx, 'docBrowse'), t(ctx, 'docBrowseSub'), () => _pickAndPreview(FileType.any)),
          row(Icons.photo_library_outlined, t(ctx, 'docGallery'), t(ctx, 'docGallerySub'), _pickOriginals),
          row(Icons.document_scanner_outlined, t(ctx, 'docScan'), t(ctx, 'docScanSub'), _scanDoc),
          row(Icons.headphones, t(ctx, 'docAudio'), t(ctx, 'docAudioSub'), () => _pickAndPreview(FileType.audio)),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  /// Photos / videos untouched, sent as documents (several at once).
  Future<void> _pickOriginals() async {
    try {
      final list = await _openGallery();
      for (final f in list) {
        if (!mounted) return;
        await _previewAndSend(f, f.path.split('/').last);
      }
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _scanDoc() async {
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.camera);
      if (x == null) return;
      final stamp = DateTime.now().millisecondsSinceEpoch;
      await _previewAndSend(File(x.path), 'Scan_$stamp.jpg');
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _previewAndSend(File file, String name) async {
    final size = await file.length();
    if (size > 50 * 1024 * 1024) {
      _snack(t(context, 'attTooBig'));
      return;
    }
    if (!mounted) return;
    final res = await Navigator.push<AttachResult>(context, MaterialPageRoute(builder: (_) => AttachPreviewScreen(file: file, name: name)));
    if (res != null) await _uploadAndSend(res);
  }

  /// Pick → preview (caption, edit / trim) → Send → upload with live % → message.
  Future<void> _pickAndPreview(FileType type) async {
    try {
      final r = await FilePicker.platform.pickFiles(type: type);
      final f = r?.files.single;
      if (f == null || f.path == null) return;
      await _previewAndSend(File(f.path!), f.name);
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _uploadAndSend(AttachResult r) async {
    final size = await r.file.length();
    final ext = fileExt(r.name);
    final safe = r.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final path = '${_info.id}/${DateTime.now().microsecondsSinceEpoch}_$safe';
    final tmpId = 'up_${DateTime.now().microsecondsSinceEpoch}';
    final cancel = UploadCancel();
    if (mounted) {
      setState(() => _messages.insert(0, {
            'id': tmpId,
            'conversation_id': _info.id,
            'sender_id': _me,
            'kind': 'file',
            'body': '📎 ${r.name}',
            'file_size': size,
            'caption': r.caption.isEmpty ? null : r.caption,
            'created_at': DateTime.now().toUtc().toIso8601String(),
            '_pending': true,
            '_uploading': true,
            '_progress': 0.0,
            '_cancel': cancel,
            '_t0': DateTime.now().millisecondsSinceEpoch,
          }));
    }
    bool ok = false;
    try {
      ok = await Media.uploadFile('chat-files', path, r.file, _mimes[ext] ?? 'application/octet-stream', cancel: cancel,
          onProgress: (p) {
        final i = _messages.indexWhere((m) => m['id'] == tmpId);
        if (i >= 0 && mounted) setState(() => _messages[i]['_progress'] = p);
      });
    } catch (e) {
      ok = false;
      _snackRaw('${t(context, 'failed')}${e.toString().contains('413') ? ' — ${t(context, 'upTooBig')}' : ' ($e)'}');
    }
    if (mounted) setState(() => _messages.removeWhere((m) => m['id'] == tmpId));
    if (ok) {
      await _insert({
        'kind': 'file',
        'body': '📎 ${r.name}',
        'media_url': path,
        'file_size': size,
        if (r.caption.isNotEmpty) 'caption': r.caption,
      });
    }
  }

  Future<void> _makePoll() async {
    final r = await Navigator.push<Map<String, dynamic>>(context, MaterialPageRoute(builder: (_) => const _PollCreateScreen()));
    if (r == null) return;
    await _insert({'kind': 'poll', 'body': '📊 ${r['q']}', 'poll': {'options': r['options']}});
  }

  Widget _localImage(Map<String, dynamic> m) {
    final prog = (m['_progress'] as double?) ?? 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Stack(alignment: Alignment.center, children: [
        Image.memory(m['_local'] as Uint8List, width: 220, fit: BoxFit.cover),
        Positioned.fill(child: Container(color: Colors.black38)),
        GestureDetector(
          onTap: () => (m['_cancel'] as UploadCancel?)?.cancel(),
          child: Stack(alignment: Alignment.center, children: [
            SizedBox(width: 52, height: 52, child: CircularProgressIndicator(value: prog == 0 ? null : prog, strokeWidth: 3.5, color: Colors.white)),
            const Icon(Icons.close, color: Colors.white),
          ]),
        ),
        Positioned(
          left: 8,
          bottom: 6,
          child: Text('${(prog * 100).round()}%${_eta(m)}',
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600, shadows: [Shadow(blurRadius: 4)])),
        ),
      ]),
    );
  }

  Widget _fileTile(Map<String, dynamic> m, Color fg) {
    final name = ((m['body'] as String?) ?? '').replaceFirst('📎 ', '');
    final ext = fileExt(name);
    final uploading = m['_uploading'] == true;
    final prog = (m['_progress'] as double?) ?? 0.0;
    final icon = const {'mp4', 'mkv', 'mov', '3gp', 'webm'}.contains(ext)
        ? Icons.videocam_outlined
        : const {'jpg', 'jpeg', 'png', 'webp', 'gif'}.contains(ext)
            ? Icons.image_outlined
            : const {'zip', 'rar', '7z'}.contains(ext)
                ? Icons.folder_zip_outlined
                : ext == 'apk'
                    ? Icons.android
                    : ext == 'pdf'
                        ? Icons.picture_as_pdf_outlined
                        : Icons.insert_drive_file_outlined;
    final cap = m['caption'] as String?;
    return GestureDetector(
      onTap: uploading
          ? null
          : () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => FileViewerScreen(path: m['media_url'] as String, name: name, size: m['file_size'] as int?))),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 190, maxWidth: 250),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(color: fg.withOpacity(0.15), borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: fg),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
                Text(
                    uploading
                        ? '${(prog * 100).round()}% · ${fmtSize(m['file_size'] as int?)}${_eta(m)}'
                        : '${fmtSize(m['file_size'] as int?)}  ·  ${t(context, 'attTapOpen')}',
                    style: TextStyle(color: fg.withOpacity(0.7), fontSize: 11)),
              ]),
            ),
            if (uploading) ...[
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => (m['_cancel'] as UploadCancel?)?.cancel(),
                child: Stack(alignment: Alignment.center, children: [
                  SizedBox(width: 34, height: 34, child: CircularProgressIndicator(value: prog == 0 ? null : prog, strokeWidth: 3, color: fg)),
                  Icon(Icons.close, size: 16, color: fg),
                ]),
              ),
            ],
          ]),
          if (cap != null && cap.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text(cap, style: TextStyle(color: fg, fontSize: 15))),
        ]),
      ),
    );
  }


  // ---------- voice ----------
  Future<void> _startRecording() async {
    try {
      if (!await _recorder.hasPermission()) {
        _snack('micDenied');
        return;
      }
      final path = '${Directory.systemTemp.path}/rec_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await _recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc), path: path);
      Fx.tap();
      _amps.clear();
      _ampSub?.cancel();
      _ampSub = _recorder.onAmplitudeChanged(const Duration(milliseconds: 100)).listen((a) => _amps.add(a.current));
      setState(() {
        _recording = true;
        _recSecs = 0;
      });
      _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => _recSecs++);
      });
    } catch (_) {
      _snack('failed');
    }
  }

  /// 40 bars, one digit (0-9) each: how loud the voice was in that slice of the recording.
  String _encodeWave(List<double> a) {
    if (a.isEmpty) return '';
    const n = 40;
    final out = StringBuffer();
    for (var i = 0; i < n; i++) {
      final from = (i * a.length / n).floor();
      final to = math.max(from + 1, ((i + 1) * a.length / n).floor()).clamp(0, a.length).toInt();
      var peak = -160.0;
      for (var j = from; j < to && j < a.length; j++) {
        if (a[j] > peak) peak = a[j];
      }
      final v = ((peak + 50) / 50).clamp(0.0, 1.0); // -50 dB (quiet) .. 0 dB (loud)
      out.write((v * 9).round());
    }
    return out.toString();
  }

  Future<void> _rm(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
  }

  Future<void> _stopRecording({required bool send}) async {
    _recTimer?.cancel();
    final secs = _recSecs;
    String? path;
    _ampSub?.cancel();
    _ampSub = null;
    final wave = _encodeWave(_amps);
    try {
      path = await _recorder.stop();
    } catch (_) {}
    if (mounted) setState(() => _recording = false);
    if (path == null) return;
    if (!send || secs < 1) {
      await _rm(path);
      return;
    }
    try {
      final bytes = await File(path).readAsBytes();
      final up = '${_info.id}/${DateTime.now().microsecondsSinceEpoch}.m4a';
      await Media.upload('chat-media', up, bytes, 'audio/mp4');
      await _insert({'kind': 'voice', 'body': '🎤 Voice message', 'media_url': up, 'duration_ms': secs * 1000, 'wave': wave});
    } catch (_) {
      _snack('failed');
    }
    await _rm(path);
  }

  Future<void> _togglePlay(Map<String, dynamic> m) async {
    final id = m['id'] as String;
    if (_playingId == id) {
      if (_isPlaying) {
        await _player.pause();
      } else {
        await _player.resume();
      }
      return;
    }
    try {
      final url = await Media.signed(m['media_url'] as String);
      setState(() {
        _playingId = id;
        _pos = Duration.zero;
        _dur = Duration.zero;
      });
      await _player.play(UrlSource(url));
    } catch (_) {
      _snack('failed');
    }
  }

  // ---------- message actions ----------
  Future<void> _react(String messageId, String emoji) async {
    final mine = (_reactions[messageId] ?? []).where((r) => r['user_id'] == _me).toList();
    try {
      if (mine.isNotEmpty && mine.first['emoji'] == emoji) {
        await _db.from('message_reactions').delete().eq('message_id', messageId).eq('user_id', _me);
      } else {
        await _db.from('message_reactions').upsert({
          'message_id': messageId,
          'user_id': _me,
          'conversation_id': _info.id,
          'emoji': emoji,
        }, onConflict: 'message_id,user_id');
        // tell the owner of the message (push notification)
        final owner = _messages.where((x) => x['id'] == messageId).firstOrNull?['sender_id'];
        if (owner != null && owner != _me) {
          _db.functions
              .invoke('send-push', body: {'message_id': messageId, 'reaction': emoji})
              .catchError((_) => FunctionResponse(status: 0));
        }
      }
      await _loadReactions();
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _unsend(Map<String, dynamic> m) async {
    try {
      await _db
          .from('messages')
          .update({'deleted_at': DateTime.now().toUtc().toIso8601String()}).eq('id', m['id']);
    } catch (_) {
      _snack('failed');
    }
  }

  // ---------- v0.4 helpers ----------
  List<Map<String, dynamic>> get _visible =>
      [for (final m in _messages) if (!_hidden.contains(m['id']) && !_expired(m)) m];

  bool _expired(Map<String, dynamic> m) {
    final e = m['expires_at'] as String?;
    return e != null && DateTime.tryParse(e)?.isBefore(DateTime.now().toUtc()) == true;
  }

  Future<void> _loadPrivacy() async {
    try {
      final p = await SharedPreferences.getInstance();
      _rrOff = p.getBool('rr_off_${_info.id}') ?? false;
      _tyOff = p.getBool('ty_off_${_info.id}') ?? false;
      if (mounted) setState(() {});
    } catch (_) {}
    try {
      await _db.rpc('purge_expired', params: {'cid': _info.id});
    } catch (_) {}
  }

  Future<void> _loadExtras() async {
    try {
      final h = await _db.from('hidden_messages').select('message_id').eq('user_id', _me);
      _hidden = {for (final r in h) r['message_id'] as String};
    } catch (_) {}
    try {
      final p = await _db.from('pinned_messages').select().eq('conversation_id', _info.id).maybeSingle();
      _pinnedId = p == null ? null : p['message_id'] as String;
      if (_pinnedId != null && !_messages.any((x) => x['id'] == _pinnedId)) {
        final pm = await _db.from('messages').select().eq('id', _pinnedId!).maybeSingle();
        _pinnedMsg = pm == null ? null : Map<String, dynamic>.from(pm);
      } else {
        _pinnedMsg = _messages.where((x) => x['id'] == _pinnedId).firstOrNull;
      }
    } catch (_) {}
    try {
      final r = await _db
          .from('conversation_members')
          .select('user_id, last_read_at, public_read_at')
          .eq('conversation_id', _info.id)
          .neq('user_id', _me);
      _reads = {for (final x in r) x['user_id'] as String: DateTime.parse((x['public_read_at'] ?? x['last_read_at']) as String).toLocal()};
    } catch (_) {}
    if (!_info.isGroup) {
      try {
        final otherId = _info.other(_me)?['id'] as String?;
        if (otherId != null) {
          final b = await _db.from('user_blocks').select().eq('user_id', _me).eq('target_id', otherId).maybeSingle();
          _iBlocked = b != null && b['blocked'] == true;
        }
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  /// Members (other than me) whose latest read message of mine is [m].
  List<Map<String, dynamic>> _seenBy(Map<String, dynamic> m) {
    final vis = _visible;
    final created = DateTime.parse(m['created_at'] as String).toLocal();
    final out = <Map<String, dynamic>>[];
    for (final e in _reads.entries) {
      if (e.value.isBefore(created)) continue;
      // is there a newer message of mine that this user has also read?
      final newer = vis.any((x) =>
          x['sender_id'] == _me &&
          DateTime.parse(x['created_at'] as String).toLocal().isAfter(created) &&
          !DateTime.parse(x['created_at'] as String).toLocal().isAfter(e.value));
      if (newer) continue;
      final p = _info.member(e.key);
      if (p != null) out.add(p);
    }
    return out;
  }

  Future<void> _hideForMe(Map<String, dynamic> m) async {
    try {
      await _db.from('hidden_messages').upsert({'user_id': _me, 'message_id': m['id']});
      setState(() => _hidden = {..._hidden, m['id'] as String});
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _togglePin(Map<String, dynamic> m) async {
    try {
      if (_pinnedId == m['id']) {
        await _db.from('pinned_messages').delete().eq('conversation_id', _info.id);
      } else {
        await _db.from('pinned_messages').upsert(
            {'conversation_id': _info.id, 'message_id': m['id'], 'pinned_by': _me},
            onConflict: 'conversation_id');
      }
      await _loadExtras();
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _remind(Map<String, dynamic> m) async {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1, 9);
    final options = <String, DateTime>{
      t(context, 'remind20'): now.add(const Duration(minutes: 20)),
      t(context, 'remind1h'): now.add(const Duration(hours: 1)),
      t(context, 'remind3h'): now.add(const Duration(hours: 3)),
      t(context, 'remindTomorrow'): tomorrow,
    };
    final picked = await showModalBottomSheet<DateTime>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(t(context, 'remindLabel'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          for (final e in options.entries)
            ListTile(
              leading: Icon(Icons.alarm, color: HC.cyan),
              title: Text(e.key),
              onTap: () => Navigator.pop(ctx, e.value),
            ),
        ]),
      ),
    );
    if (picked == null) return;
    try {
      await _db.from('reminders').insert({
        'user_id': _me,
        'conversation_id': _info.id,
        'message_id': m['id'],
        'preview': _previewText(m),
        'remind_at': picked.toUtc().toIso8601String(),
      });
      _snack('reminderSet');
    } catch (_) {
      _snack('failed');
    }
  }

  Future<void> _forward(Map<String, dynamic> m) async {
    List<ChatPreview> chats = [];
    try {
      chats = await ChatListRepo.load();
    } catch (_) {}
    if (!mounted) return;
    final target = await showModalBottomSheet<ChatPreview>(
      context: context,
      backgroundColor: HC.panel,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(t(context, 'forwardTo'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final c in chats)
                  ListTile(
                    leading: Avatar(url: c.info.avatar(_me), name: c.info.title(_me), group: c.info.isGroup),
                    title: Text(c.info.title(_me)),
                    onTap: () => Navigator.pop(ctx, c),
                  ),
              ]),
            ),
          ]),
        ),
      ),
    );
    if (target == null) return;
    try {
      var media = m['media_url'] as String?;
      if (media != null && target.info.id != _info.id) {
        final ext = media.contains('.') ? media.substring(media.lastIndexOf('.')) : '';
        final dest = '${target.info.id}/${DateTime.now().microsecondsSinceEpoch}$ext';
        try {
          await _db.storage.from('chat-media').copy(media, dest);
          media = dest;
        } catch (_) {}
      }
      final row = await _db
          .from('messages')
          .insert({
            'conversation_id': target.info.id,
            'sender_id': _me,
            'kind': m['kind'],
            'body': m['body'],
            if (media != null) 'media_url': media,
            if (m['duration_ms'] != null) 'duration_ms': m['duration_ms'],
          })
          .select()
          .single();
      _db.functions.invoke('send-push', body: {'message_id': row['id']}).catchError((_) => FunctionResponse(status: 0));
      if (target.info.id == _info.id) _addMessage(Map<String, dynamic>.from(row));
      _snack('forwarded');
    } catch (_) {
      _snack('failed');
    }
  }

  void _deleteSheet(Map<String, dynamic> m) {
    final mine = m['sender_id'] == _me;
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(Icons.visibility_off_outlined, color: HC.cyan),
            title: Text(t(context, 'deleteForYou')),
            onTap: () {
              Navigator.pop(ctx);
              _hideForMe(m);
            },
          ),
          if (mine)
            ListTile(
              leading: Icon(Icons.delete_outline, color: HC.red),
              title: Text(t(context, 'unsendEveryone'), style: TextStyle(color: HC.red)),
              onTap: () {
                Navigator.pop(ctx);
                _unsend(m);
              },
            ),
        ]),
      ),
    );
  }

  void _moreSheet(Map<String, dynamic> m) {
    final mine = m['sender_id'] == _me;
    final isText = m['kind'] == 'text';
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(Icons.alarm_add_outlined, color: HC.cyan),
            title: Text(t(context, 'setReminder')),
            onTap: () {
              Navigator.pop(ctx);
              _remind(m);
            },
          ),
          ListTile(
            leading: Icon(Icons.push_pin_outlined, color: HC.cyan),
            title: Text(t(context, _pinnedId == m['id'] ? 'unpinMessage' : 'pinMessage')),
            onTap: () {
              Navigator.pop(ctx);
              _togglePin(m);
            },
          ),
          ListTile(
            leading: Icon(Icons.forward_to_inbox_outlined, color: HC.cyan),
            title: Text(t(context, 'forward')),
            onTap: () {
              Navigator.pop(ctx);
              _forward(m);
            },
          ),
          if (mine && isText)
            ListTile(
              leading: Icon(Icons.edit, color: HC.cyan),
              title: Text(t(context, 'edit')),
              onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  _editing = m;
                  _replyTo = null;
                  _input.text = m['body'] as String;
                  _input.selection = TextSelection.collapsed(offset: _input.text.length);
                });
              },
            ),
        ]),
      ),
    );
  }

  static const _moreEmojis = [
    '👍', '❤️', '😂', '😮', '😢', '😡', '🙏', '🔥', '🎉', '👏', '😍', '🥳', '😎', '🤔', '😭', '💯', '👀', '🙌',
    '😅', '🤣', '😊', '😘', '🥰', '😴', '🤯', '💪', '👌', '✅', '❌', '💔', '😇', '🤝',
  ];

  Future<void> _pickEmoji(Map<String, dynamic> m) async {
    final e = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Wrap(spacing: 14, runSpacing: 14, alignment: WrapAlignment.center, children: [
            for (final x in _moreEmojis)
              GestureDetector(onTap: () => Navigator.pop(ctx, x), child: Text(x, style: const TextStyle(fontSize: 32))),
          ]),
        ),
      ),
    );
    if (e != null) _react(m['id'] as String, e);
  }

  void _showMenu(Map<String, dynamic> m) {
    Fx.tap();
    final mine = m['sender_id'] == _me;
    final isText = m['kind'] == 'text';
    final myReact = (_reactions[m['id']] ?? []).where((r) => r['user_id'] == _me).map((r) => r['emoji']).firstOrNull;

    Widget action(IconData icon, String label, VoidCallback onTap, {Color? color}) => Expanded(
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, color: color ?? HC.text),
                const SizedBox(height: 4),
                Text(label, style: TextStyle(color: color ?? HC.text, fontSize: 12)),
              ]),
            ),
          ),
        );

    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'menu',
      barrierColor: Colors.black.withOpacity(0.72),
      transitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (ctx, _, __) {
        void close() => Navigator.pop(ctx);
        return Material(
          color: Colors.transparent,
          child: SafeArea(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: close,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                        decoration: BoxDecoration(
                          color: HC.panel,
                          borderRadius: BorderRadius.circular(30),
                          border: Border.all(color: HC.border),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          for (final e in ['❤️', '😆', '😮', '😢', '😡', '👍'])
                            GestureDetector(
                              onTap: () {
                                close();
                                _react(m['id'] as String, e);
                              },
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                margin: const EdgeInsets.symmetric(horizontal: 2),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: myReact == e ? HC.cyan.withOpacity(0.3) : Colors.transparent,
                                ),
                                child: Text(e, style: const TextStyle(fontSize: 28)),
                              ),
                            ),
                          GestureDetector(
                            onTap: () {
                              close();
                              _pickEmoji(m);
                            },
                            child: Container(
                              margin: const EdgeInsets.only(left: 4),
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(shape: BoxShape.circle, color: HC.panel2),
                              child: Icon(Icons.add, color: HC.cyan),
                            ),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 14),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.4),
                        child: SingleChildScrollView(child: _bubbleBox(m, mine, preview: true)),
                      ),
                      const SizedBox(height: 14),
                      Container(
                        width: MediaQuery.of(context).size.width - 32,
                        decoration: BoxDecoration(
                          color: HC.panel,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: HC.border),
                        ),
                        child: Row(children: [
                          action(Icons.reply, t(context, 'reply'), () {
                            close();
                            setState(() {
                              _replyTo = m;
        Future.delayed(const Duration(milliseconds: 60), () {
          if (mounted) _inputFocus.requestFocus();
        });
                              _editing = null;
                            });
                          }),
                          if (isText)
                            action(Icons.copy, t(context, 'copy'), () {
                              close();
                              Clipboard.setData(ClipboardData(text: m['body'] as String));
                              _snack('copied');
                            }),
                          action(Icons.delete_outline, t(context, 'delete'), () {
                            close();
                            _deleteSheet(m);
                          }, color: HC.red),
                          action(Icons.more_horiz, t(context, 'more'), () {
                            close();
                            _moreSheet(m);
                          }),
                        ]),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showInfo() {
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(_info.title(_me), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          ),
          if (_info.isGroup) ...[
            ListTile(
              leading: Icon(Icons.edit_outlined, color: HC.cyan),
              title: Text(t(context, 'renameGroup')),
              onTap: () async {
                Navigator.pop(ctx);
                final v = await promptText(context,
                    title: t(context, 'renameGroup'), initial: _info.groupTitle ?? '', hint: t(context, 'groupName'), maxLength: 50);
                if (v == null || v.isEmpty) return;
                try {
                  await _db.rpc('update_group', params: {'cid': _info.id, 'new_title': v});
                  if (mounted) setState(() => _info.groupTitle = v);
                } catch (_) {
                  _snack('failed');
                }
              },
            ),
            ListTile(
              leading: Icon(Icons.photo_camera_outlined, color: HC.cyan),
              title: Text(t(context, 'changeGroupPhoto')),
              onTap: () async {
                Navigator.pop(ctx);
                try {
                  final url = await pickAndUploadImage('group-${_info.id}', maxWidth: 512);
                  if (url == null) return;
                  await _db.rpc('update_group', params: {'cid': _info.id, 'new_photo': url});
                  if (mounted) setState(() => _info.photoUrl = url);
                } catch (_) {
                  _snack('failed');
                }
              },
            ),
          ],
          for (final p in _info.members)
            ListTile(
              onTap: p['id'] == _me
                  ? null
                  : () {
                      Navigator.pop(ctx);
                      Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(userId: p['id'] as String)));
                    },
              leading: Avatar(
                  url: p['avatar_url'] as String?,
                  name: p['display_name'] as String,
                  online: PresenceService.instance.isOnline(p['id'] as String)),
              title: Text(Nick.of(p)),
            ),
          if (_info.isGroup)
            ListTile(
              leading: Icon(Icons.exit_to_app, color: HC.red),
              title: Text(t(context, 'leaveGroup'), style: TextStyle(color: HC.red)),
              onTap: () async {
                Navigator.pop(ctx);
                try {
                  await _db
                      .from('conversation_members')
                      .delete()
                      .eq('conversation_id', _info.id)
                      .eq('user_id', _me);
                  if (mounted) Navigator.pop(context);
                } catch (_) {
                  _snack('failed');
                }
              },
            ),
        ]),
      ),
    );
  }

  @override
  void dispose() {
    LocalCache.put('msgs_${_info.id}', [for (final m in _messages.take(60)) if (m['_pending'] != true) m]);
    PresenceService.instance.removeListener(_refresh);
    PresenceService.instance.setTyping(false, shareName: _shareName);
    _stopTyping?.cancel();
    _expTimer?.cancel();
    _recTimer?.cancel();
    for (final tm in _typers.values) {
      tm.cancel();
    }
    _poll?.cancel();
    if (_msgCh != null) _db.removeChannel(_msgCh!);
    if (_typingCh != null) _db.removeChannel(_typingCh!);
    if (_reactCh != null) _db.removeChannel(_reactCh!);
    if (_extraCh != null) _db.removeChannel(_extraCh!);
    if (PushService.activeConversationId == _info.id) PushService.activeConversationId = null;
    _player.dispose();
    _recorder.dispose();
    _outSub?.cancel();
    _ampSub?.cancel();
    _inputFocus.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ---------- UI ----------
  String _mmss(int s) => '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  String _dayLabel(DateTime d) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return t(context, 'today');
    if (diff == 1) return t(context, 'yesterday');
    return DateFormat('d MMM yyyy').format(d);
  }

  String _previewText(Map<String, dynamic> m) {
    if (m['deleted_at'] != null) return t(context, 'removed');
    if (m['kind'] == 'image') return t(context, 'photo');
    if (m['kind'] == 'voice') return t(context, 'voice');
    if (CallLog.isCall(m['body'])) return '📞 ${CallLog.parse(m['body'] as String).video ? t(context, 'videoCall') : t(context, 'voiceCall')}';
    return m['body'] as String;
  }

  @override
  Widget build(BuildContext context) {
    final title = _info.title(_me);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 0,
        title: GestureDetector(
          onTap: () {
            final other = _info.other(_me)?['id'] as String?;
            if (!_info.isGroup && other != null) {
              Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(userId: other)))
                  .then((_) => setState(() {}));
            } else {
              _showInfo();
            }
          },
          child: Row(children: [
            Avatar(
                url: _info.avatar(_me),
                name: title,
                group: _info.isGroup,
                online: !_info.isGroup && PresenceService.instance.isOnline(_info.other(_me)?['id'] as String? ?? '')),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  ),
                  if (_streak >= 2) Text('  🔥$_streak', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                ]),
                Text(_status(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12, color: _typerNames.isNotEmpty ? HC.cyan : HC.dim)),
              ]),
            ),
          ]),
        ),
        actions: [
          IconButton(
              icon: const Icon(Icons.search),
              onPressed: () async {
                final hit = await Navigator.push<Map<String, dynamic>>(
                    context, MaterialPageRoute(builder: (_) => ChatSearchScreen(info: _info)));
                if (hit != null) _jumpTo(hit);
              }),
          if (!_info.isGroup && _info.other(_me) != null) ...[
            IconButton(icon: const Icon(Icons.call_outlined), onPressed: () => _call(false)),
            IconButton(icon: const Icon(Icons.videocam_outlined), onPressed: () => _call(true)),
          ],
          IconButton(icon: const Icon(Icons.info_outline), onPressed: _openInfo),
        ],
      ),
      body: Column(children: [
        if (_pinnedId != null && _pinnedMsg != null)
          Container(
            margin: const EdgeInsets.fromLTRB(10, 0, 10, 4),
            padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
            decoration: BoxDecoration(
              color: HC.panel,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: HC.border),
            ),
            child: Row(children: [
              Icon(Icons.push_pin, color: HC.cyan, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(_previewText(_pinnedMsg!),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
              ),
              IconButton(
                  icon: const Icon(Icons.close, size: 16),
                  tooltip: t(context, 'unpinMessage'),
                  onPressed: () => _togglePin(_pinnedMsg!)),
            ]),
          ),
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            reverse: true,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            itemCount: _visible.length + (_typerNames.isNotEmpty ? 1 : 0),
            itemBuilder: (_, i) {
              if (_typerNames.isNotEmpty) {
                if (i == 0) return _typingBubble();
                return _row(i - 1);
              }
              return _row(i);
            },
          ),
        ),
        SafeArea(
          top: false,
          child: _iBlocked
              ? Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(children: [
                    Icon(Icons.block, color: HC.red, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text(t(context, 'youBlocked'), style: TextStyle(color: HC.dim))),
                    TextButton(
                      onPressed: () async {
                        final id = _info.other(_me)?['id'] as String?;
                        if (id == null) return;
                        await ChatListRepo.setBlock(id, blocked: false);
                        _loadExtras();
                      },
                      child: Text(t(context, 'unblock')),
                    ),
                  ]),
                )
              : _inputBar(),
        ),
      ]),
    );
  }

  Widget _row(int i) {
    final vis = _visible;
    final m = vis[i];
    final created = DateTime.parse(m['created_at'] as String).toLocal();
    final older = i + 1 < vis.length ? DateTime.parse(vis[i + 1]['created_at'] as String).toLocal() : null;
    final showDay = older == null || older.year != created.year || older.month != created.month || older.day != created.day;
    final selected = _selectedId == m['id'];
    return Column(children: [
      if (showDay)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(_dayLabel(created), style: TextStyle(color: HC.dim, fontSize: 12)),
        ),
      if (selected)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(DateFormat('d MMM yyyy, h:mm a').format(created),
              style: TextStyle(color: HC.dim, fontSize: 12)),
        ),
      AnimatedContainer(
        key: _msgKeys.putIfAbsent(m['id'] as String, () => GlobalKey()),
        duration: const Duration(milliseconds: 300),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: _highlightId == m['id'] ? const Color(0x55FFD54F) : Colors.transparent,
        ),
        child: _bubble(i, vis, m, created, selected),
      ),
    ]);
  }

  final Map<String, GlobalKey> _msgKeys = {};
  String? _highlightId;

  /// Go to a message found by the search: load from its date if needed, scroll there and flash it.
  Future<void> _jumpTo(Map<String, dynamic> target) async {
    final id = target['id'] as String;
    if (!_messages.any((x) => x['id'] == id)) {
      try {
        final rows = await _db
            .from('messages')
            .select()
            .eq('conversation_id', _info.id)
            .gte('created_at', target['created_at'] as String)
            .order('created_at', ascending: false)
            .limit(600);
        if (!mounted) return;
        setState(() {
          _messages
            ..clear()
            ..addAll([for (final r in rows) Map<String, dynamic>.from(r)]);
          _hasMore = true;
        });
      } catch (_) {
        return;
      }
    }
    setState(() => _highlightId = id);
    for (var k = 0; k < 10; k++) {
      await Future.delayed(const Duration(milliseconds: 120));
      if (!mounted) return;
      final ctx = _msgKeys[id]?.currentContext;
      if (ctx != null) {
        await Scrollable.ensureVisible(ctx, alignment: 0.5, duration: const Duration(milliseconds: 300));
        break;
      }
      final idx = _visible.indexWhere((x) => x['id'] == id);
      if (idx >= 0 && _scroll.hasClients) {
        _scroll.jumpTo((idx * (70.0 + k * 25)).clamp(0.0, _scroll.position.maxScrollExtent).toDouble());
      }
    }
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted && _highlightId == id) setState(() => _highlightId = null);
    });
  }

  bool _isEmojiOnly(String b) {
    final s = b.trim();
    return s.isNotEmpty &&
        s.runes.length <= 8 &&
        s.runes.any((r) => r > 0x2100) &&
        !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(s);
  }

  Widget _callTile(Map<String, dynamic> m, bool mine) {
    final c = CallLog.parse(m['body'] as String);
    final missedIn = !c.completed && !mine; // someone called me and I did not pick up
    final label = c.video ? t(context, 'videoCall') : t(context, 'voiceCall');
    final title = missedIn
        ? (c.video ? t(context, 'missedVideo') : t(context, 'missedVoice'))
        : (!c.completed ? t(context, 'noAnswer') : label);
    final sub = c.completed
        ? CallLog.mmss(c.seconds)
        : DateFormat.jm().format(DateTime.parse(m['created_at'] as String).toLocal());
    final col = missedIn ? HC.red : HC.cyan;
    return GestureDetector(
      onTap: () => _call(c.video),
      child: Container(
        width: 230,
        margin: const EdgeInsets.symmetric(vertical: 2),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: HC.panel,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: col.withOpacity(0.6)),
        ),
        child: Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(shape: BoxShape.circle, color: col.withOpacity(0.18)),
            child: Icon(
              missedIn
                  ? (c.video ? Icons.missed_video_call : Icons.phone_missed)
                  : (c.video ? Icons.videocam : (mine ? Icons.call_made : Icons.call_received)),
              color: col,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(color: missedIn ? HC.red : HC.text, fontWeight: FontWeight.w700, fontSize: 15)),
              const SizedBox(height: 2),
              Text(sub, style: TextStyle(color: HC.dim, fontSize: 12)),
            ]),
          ),
          Icon(c.video ? Icons.videocam_outlined : Icons.call_outlined, color: HC.dim, size: 20),
        ]),
      ),
    );
  }

  Widget _bubbleBox(Map<String, dynamic> m, bool mine, {bool preview = false, bool prevSame = false, bool nextSame = false}) {
    final deleted = m['deleted_at'] != null;
    final fg = mine ? HC.onCyan : HC.text;
    final maxW = MediaQuery.of(context).size.width * 0.72;

    // big thumbs-up like: no bubble
    if (!deleted && m['kind'] == 'text' && _isEmojiOnly(m['body'] as String)) {
      final body = m['body'] as String;
      final double sc = ((m['scale'] as num?)?.toDouble() ?? 1.0).clamp(1.0, 4.0).toDouble();
      final base = body.runes.length <= 3 ? 48.0 : 30.0;
      return Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text(body, style: TextStyle(fontSize: base * sc)));
    }

    if (!deleted && CallLog.isCall(m['body'])) return _callTile(m, mine);

    Widget content;
    if (deleted) {
      content = Text(t(context, 'removed'), style: TextStyle(color: HC.dim, fontStyle: FontStyle.italic));
    } else if (m['kind'] == 'image') {
      content = preview
          ? Icon(Icons.image, color: HC.dim, size: 48)
          : (m['_local'] != null ? _localImage(m) : _SignedImage(path: m['media_url'] as String));
    } else if (m['kind'] == 'file') {
      content = _fileTile(m, fg);
    } else if (m['kind'] == 'poll') {
      content = _PollTile(m: m, fg: fg, me: _me);
    } else if (m['kind'] == 'voice') {
      content = _voiceTile(m, fg);
    } else {
      final st = TextStyle(color: fg, fontSize: 16, height: 1.25);
      final isText = m['kind'] == 'text' && !preview;
      if (isText && mine && m['body_orig'] != null) {
        // I see what I wrote; tap the note to see / edit what the other person got
        content = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(m['body_orig'] as String, style: st),
          const SizedBox(height: 2),
          GestureDetector(
            onTap: () => _editSent(m),
            child: Text('↔ ${t(context, 'trViewSent')}', style: st.copyWith(fontSize: 10, color: fg.withOpacity(0.65))),
          ),
        ]);
      } else if (isText && !mine && _tr.enabled && !CallLog.isCall(m['body'])) {
        final key = '${m['id']}|${_tr.showLang}';
        if (_tr.auto && _tr.showLang.isNotEmpty && _trAsked.add(key)) _translateMsg(m);
        final tr = _trCache[key];
        content = Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Flexible(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(tr ?? (m['body'] as String), style: st),
              if (tr != null)
                Text(t(context, 'trTranslated'), style: st.copyWith(fontSize: 10, color: fg.withOpacity(0.6))),
            ]),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () => _translatorFor(m),
            child: Icon(Icons.translate, size: 16, color: fg.withOpacity(0.7)),
          ),
        ]);
      } else {
        content = Text(m['body'] as String, style: st);
      }
    }
    final isImage = !deleted && m['kind'] == 'image' && !preview;

    Widget? quote;
    if (m['reply_to'] != null && !deleted) {
      final orig = _messages.where((x) => x['id'] == m['reply_to']).firstOrNull;
      final who = orig == null ? '' : Nick.of(_info.member(orig['sender_id'] as String));
      quote = Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        decoration: BoxDecoration(
          color: fg.withOpacity(0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border(left: BorderSide(color: fg.withOpacity(0.7), width: 3)),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (who.isNotEmpty) Text(who, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.bold)),
          Text(orig == null ? '…' : _previewText(orig),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg.withOpacity(0.85), fontSize: 13)),
        ]),
      );
    }

    const big = Radius.circular(20);
    const small = Radius.circular(5);
    final radius = mine
        ? BorderRadius.only(
            topLeft: big, bottomLeft: big, topRight: prevSame ? small : big, bottomRight: nextSame ? small : big)
        : BorderRadius.only(
            topRight: big, bottomRight: big, topLeft: prevSame ? small : big, bottomLeft: nextSame ? small : big);

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxW),
      child: Container(
        padding: isImage ? const EdgeInsets.all(3) : const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: deleted ? Colors.transparent : (mine ? HC.cyan : HC.panel),
          border: Border.all(color: deleted ? HC.border : (mine ? HC.cyan : HC.border)),
          borderRadius: radius,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (quote != null) quote,
            content,
            if (m['edited_at'] != null && !deleted)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(t(context, 'edited'), style: TextStyle(color: fg.withOpacity(0.6), fontSize: 10)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _bubble(int i, List<Map<String, dynamic>> vis, Map<String, dynamic> m, DateTime created, bool selected) {
    final mine = m['sender_id'] == _me;
    final deleted = m['deleted_at'] != null;
    final group = _info.isGroup;
    final sender = _info.member(m['sender_id'] as String);
    final senderName = Nick.of(sender);
    // list is newest-first: i+1 is older, i-1 is newer
    final prevSame = i + 1 < vis.length && vis[i + 1]['sender_id'] == m['sender_id'];
    final nextSame = i - 1 >= 0 && vis[i - 1]['sender_id'] == m['sender_id'];

    final reacts = _reactions[m['id']] ?? [];
    final counts = <String, int>{};
    for (final r in reacts) {
      counts[r['emoji'] as String] = (counts[r['emoji']] ?? 0) + 1;
    }

    // seen info (my messages only)
    final seenBy = mine && !deleted ? _seenBy(m) : <Map<String, dynamic>>[];
    final isLastMine = mine && vis.indexWhere((x) => x['sender_id'] == _me) == i;
    final seenAt = m['seen_at'] != null ? DateTime.parse(m['seen_at'] as String).toLocal() : null;

    Widget? footer;
    if (mine && !deleted) {
      if (m['_pending'] == true) {
        footer = Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.schedule, size: 13, color: HC.dim),
          const SizedBox(width: 4),
          Text(t(context, 'sending'), style: TextStyle(color: HC.dim, fontSize: 11)),
        ]);
      } else if (seenBy.isNotEmpty) {
        footer = Row(mainAxisSize: MainAxisSize.min, children: [
          if (selected)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                  seenAt != null && !group ? '${t(context, 'seen')} ${DateFormat.jm().format(seenAt)}' : t(context, 'seen'),
                  style: TextStyle(color: HC.dim, fontSize: 11)),
            ),
          for (final p in seenBy.take(6))
            Padding(
              padding: const EdgeInsets.only(left: 2),
              child: Avatar(url: p['avatar_url'] as String?, name: p['display_name'] as String, radius: 8),
            ),
        ]);
      } else if (isLastMine || selected) {
        final delivered = m['delivered_at'] != null;
        footer = Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(delivered ? Icons.check_circle : Icons.check_circle_outline,
              size: 13, color: delivered ? HC.cyan : HC.dim.withOpacity(0.9)),
          const SizedBox(width: 4),
          Text(t(context, delivered ? 'delivered' : 'sent'), style: TextStyle(color: HC.dim, fontSize: 11)),
        ]);
      }
    }

    final bubble = SwipeToReply(
      enabled: !deleted,
      fromRight: mine,
      onReply: () => setState(() {
        _replyTo = m;
        Future.delayed(const Duration(milliseconds: 60), () {
          if (mounted) _inputFocus.requestFocus();
        });
        _editing = null;
      }),
      child: GestureDetector(
        onTap: () => setState(() => _selectedId = selected ? null : m['id'] as String),
        onLongPress: deleted ? null : () => _showMenu(m),
        child: _bubbleBox(m, mine, prevSame: prevSame, nextSame: nextSame),
      ),
    );

    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        if (!mine && group && !prevSame)
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 2),
            child: Text(senderName, style: TextStyle(color: HC.dim, fontSize: 11)),
          ),
        bubble,
        if (counts.isNotEmpty && !deleted)
          Transform.translate(
            offset: const Offset(0, -4),
            child: Wrap(spacing: 4, children: [
              for (final e in counts.entries)
                GestureDetector(
                  onTap: () => _react(m['id'] as String, e.key),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: HC.panel2,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: HC.border),
                    ),
                    child: Text(e.value > 1 ? '${e.key} ${e.value}' : e.key, style: const TextStyle(fontSize: 13)),
                  ),
                ),
            ]),
          ),
        if (footer != null) Padding(padding: const EdgeInsets.only(top: 2, right: 2, bottom: 2), child: footer),
      ],
    );

    return Padding(
      padding: EdgeInsets.only(top: prevSame ? 1.5 : 6, bottom: nextSame ? 1.5 : 2),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!mine)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: nextSame
                  ? const SizedBox(width: 28)
                  : Avatar(url: sender?['avatar_url'] as String?, name: senderName, radius: 14),
            ),
          Flexible(child: column),
        ],
      ),
    );
  }

  /// bar heights 0..1; old messages without a stored wave get a stable pseudo-random shape
  List<double> _waveOf(Map<String, dynamic> m) {
    final w = m['wave'] as String?;
    if (w != null && w.length >= 8) {
      return [for (final c in w.codeUnits) ((c - 48).clamp(0, 9)) / 9.0];
    }
    var h = (m['id'] as String).hashCode;
    final out = <double>[];
    for (var i = 0; i < 40; i++) {
      h = (h * 1103515245 + 12345) & 0x7fffffff;
      out.add(0.2 + (h % 1000) / 1000 * 0.8);
    }
    return out;
  }

  Widget _voiceTile(Map<String, dynamic> m, Color fg) {
    final id = m['id'] as String;
    final playing = _playingId == id && _isPlaying;
    final total = Duration(milliseconds: (m['duration_ms'] as int?) ?? 0);
    final progress = (_playingId == id && _dur.inMilliseconds > 0)
        ? (_pos.inMilliseconds / _dur.inMilliseconds).clamp(0.0, 1.0).toDouble()
        : 0.0;
    return SizedBox(
      width: 200,
      child: Row(children: [
        GestureDetector(
          onTap: () => _togglePlay(m),
          child: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, size: 38, color: fg),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SizedBox(
            height: 30,
            child: CustomPaint(painter: _WavePainter(_waveOf(m), progress, fg)),
          ),
        ),
        const SizedBox(width: 8),
        Text(_mmss(total.inSeconds), style: TextStyle(color: fg, fontSize: 12)),
      ]),
    );
  }

  Widget _banner(IconData icon, String title, String body, VoidCallback onClose) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 0),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        color: HC.panel,
        border: Border(left: BorderSide(color: HC.cyan, width: 3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(children: [
        Icon(icon, color: HC.cyan, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(color: HC.cyan, fontSize: 12, fontWeight: FontWeight.bold)),
            Text(body, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: HC.dim, fontSize: 13)),
          ]),
        ),
        IconButton(icon: const Icon(Icons.close, size: 18), onPressed: onClose),
      ]),
    );
  }

  final GlobalKey _fieldKey = GlobalKey();

  Widget _inputBar() {
    if (_recording) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
        child: Row(children: [
          IconButton(icon: Icon(Icons.delete_outline, color: HC.red), onPressed: () => _stopRecording(send: false)),
          Icon(Icons.fiber_manual_record, color: HC.red, size: 14),
          const SizedBox(width: 8),
          Text(_mmss(_recSecs), style: const TextStyle(fontSize: 16)),
          const SizedBox(width: 12),
          Text(t(context, 'recording'), style: TextStyle(color: HC.dim)),
          const Spacer(),
          IconButton(icon: Icon(Icons.send_rounded, color: HC.cyan), onPressed: () => _stopRecording(send: true)),
        ]),
      );
    }
    final hasText = _input.text.trim().isNotEmpty;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (_replyTo != null)
        _banner(
          Icons.reply,
          '${t(context, 'replyingTo')} ${_replyTo!['sender_id'] == _me ? t(context, 'you') : Nick.of(_info.member(_replyTo!['sender_id'] as String))}',
          _previewText(_replyTo!),
          () => setState(() => _replyTo = null),
        ),
      if (_editing != null)
        _banner(Icons.edit, t(context, 'editing'), _editing!['body'] as String, () {
          setState(() => _editing = null);
          _input.clear();
        }),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          // one stable slot: the text field must keep its position or the keyboard closes
          hasText
              ? const SizedBox.shrink(key: ValueKey('lead_empty'))
              : Row(key: const ValueKey('lead_btns'), mainAxisSize: MainAxisSize.min, children: [
                  IconButton(icon: Icon(Icons.image_outlined, color: HC.cyan), onPressed: _attach),
                  IconButton(icon: Icon(Icons.mic_none, color: HC.cyan), onPressed: _startRecording),
                  IconButton(icon: Icon(Icons.emoji_emotions_outlined, color: HC.cyan), onPressed: _emojiTray),
                ]),
          Expanded(
            key: _fieldKey,
            child: HudField(
              controller: _input,
              focusNode: _inputFocus,
              hint: t(context, 'message'),
              pill: true,
              minLines: 1,
              maxLines: 5,
              capitalization: TextCapitalization.sentences,
              onChanged: _onChanged,
            ),
          ),
          if (hasText)
            IconButton(
                icon: Icon(Icons.auto_awesome, color: _tplPick != null ? HC.cyan : HC.dim),
                onPressed: _pickTemplate),
          if (hasText)
            IconButton(icon: Icon(Icons.send_rounded, color: HC.cyan), onPressed: _sendText)
          else
            GrowEmojiButton(
              emoji: '👍',
              onSend: (sc) => _sendEmoji('👍', sc),
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Icon(Icons.thumb_up_alt, color: HC.cyan),
              ),
            ),
        ]),
      ),
    ]);
  }
}

/// Photos I just sent stay in memory so they appear instantly (no second download).
final Map<String, Uint8List> _sentImgs = {};

class _SignedImage extends StatefulWidget {
  final String path;
  const _SignedImage({required this.path});
  @override
  State<_SignedImage> createState() => _SignedImageState();
}

class _SignedImageState extends State<_SignedImage> {
  late final Future<String> _url = Media.signed(widget.path);

  @override
  Widget build(BuildContext context) {
    final mem = _sentImgs[widget.path];
    if (mem != null) {
      return GestureDetector(
        onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => Scaffold(
                    backgroundColor: Colors.black,
                    appBar: AppBar(backgroundColor: Colors.black),
                    body: Center(child: InteractiveViewer(child: Image.memory(mem)))))),
        child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.memory(mem, width: 220, fit: BoxFit.cover)),
      );
    }
    return FutureBuilder<String>(
      future: _url,
      builder: (context, snap) {
        if (snap.hasError) {
          return const SizedBox(width: 200, height: 100, child: Center(child: Icon(Icons.broken_image)));
        }
        if (!snap.hasData) {
          return const SizedBox(width: 200, height: 160, child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
        }
        final url = snap.data!;
        return GestureDetector(
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _FullImage(url: url))),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.network(url, width: 220, fit: BoxFit.cover),
          ),
        );
      },
    );
  }
}

class _FullImage extends StatelessWidget {
  final String url;
  const _FullImage({required this.url});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
      body: Center(child: InteractiveViewer(child: Image.network(url))),
    );
  }
}


class TypingDots extends StatefulWidget {
  const TypingDots({super.key});
  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < 3; i++)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 2.5),
            width: 8,
            height: 8,
            transform: Matrix4.translationValues(0, -4 * math.max(0.0, math.sin((_c.value * 2 * math.pi) - i * 0.9)), 0),
            decoration: BoxDecoration(shape: BoxShape.circle, color: HC.dim),
          ),
      ]),
    );
  }
}


/// Drag a message sideways to reply to it (like Messenger).
class SwipeToReply extends StatefulWidget {
  final Widget child;
  final VoidCallback onReply;
  final bool enabled;
  final bool fromRight; // my messages sit on the right, so they are dragged to the left
  const SwipeToReply({super.key, required this.child, required this.onReply, this.enabled = true, this.fromRight = false});
  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply> with SingleTickerProviderStateMixin {
  double _dx = 0;
  bool _fired = false;
  late final AnimationController _back = AnimationController(vsync: this, duration: const Duration(milliseconds: 180))
    ..addListener(() => setState(() => _dx = _from * (1 - Curves.easeOut.transform(_back.value))));
  double _from = 0;

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final dir = widget.fromRight ? -1.0 : 1.0;
    final progress = (_dx.abs() / 64).clamp(0.0, 1.0).toDouble();
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) {
        _back.stop();
        _fired = false;
      },
      onHorizontalDragUpdate: (d) {
        var v = _dx + d.delta.dx;
        v = widget.fromRight ? v.clamp(-90.0, 0.0).toDouble() : v.clamp(0.0, 90.0).toDouble();
        setState(() => _dx = v);
        if (!_fired && _dx.abs() >= 64) {
          _fired = true;
          HapticFeedback.mediumImpact();
        }
      },
      onHorizontalDragEnd: (_) {
        if (_fired) widget.onReply();
        _from = _dx;
        _back.forward(from: 0);
      },
      onHorizontalDragCancel: () {
        _from = _dx;
        _back.forward(from: 0);
      },
      child: Stack(alignment: widget.fromRight ? Alignment.centerRight : Alignment.centerLeft, children: [
        Positioned.fill(
          child: Align(
            alignment: widget.fromRight ? Alignment.centerRight : Alignment.centerLeft,
            child: Opacity(
              opacity: progress,
              child: Icon(Icons.reply, color: HC.cyan, size: 22 * (0.6 + 0.4 * progress)),
            ),
          ),
        ),
        Transform.translate(offset: Offset(_dx * dir.abs(), 0), child: widget.child),
      ]),
    );
  }
}


class _WavePainter extends CustomPainter {
  final List<double> bars;
  final double progress;
  final Color color;
  _WavePainter(this.bars, this.progress, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final n = bars.length;
    if (n == 0) return;
    final slot = size.width / n;
    final w = math.max(2.0, slot * 0.55);
    for (var i = 0; i < n; i++) {
      final h = math.max(4.0, bars[i] * size.height);
      final x = i * slot + slot / 2;
      final played = (i + 0.5) / n <= progress;
      final paint = Paint()
        ..color = color.withOpacity(played ? 1.0 : 0.4)
        ..strokeWidth = w
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(x, size.height / 2 - h / 2), Offset(x, size.height / 2 + h / 2), paint);
    }
  }

  @override
  bool shouldRepaint(_WavePainter o) => o.progress != progress || o.bars != bars || o.color != color;
}


/// A poll message: tap an option to vote (one vote per person, can be changed). Shows live counts.
class _PollTile extends StatefulWidget {
  final Map<String, dynamic> m;
  final Color fg;
  final String me;
  const _PollTile({required this.m, required this.fg, required this.me});
  @override
  State<_PollTile> createState() => _PollTileState();
}

class _PollTileState extends State<_PollTile> {
  final _db = Supabase.instance.client;
  Map<int, int> _counts = {};
  int? _mine;
  Timer? _t;

  String get _id => widget.m['id'] as String;

  @override
  void initState() {
    super.initState();
    _load();
    _t = Timer.periodic(const Duration(seconds: 8), (_) => _load());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (widget.m['_pending'] == true) return;
    try {
      final rows = await _db.from('poll_votes').select('option,user_id').eq('message_id', _id);
      final c = <int, int>{};
      int? mine;
      for (final r in rows) {
        final o = r['option'] as int;
        c[o] = (c[o] ?? 0) + 1;
        if (r['user_id'] == widget.me) mine = o;
      }
      if (mounted) setState(() {
        _counts = c;
        _mine = mine;
      });
    } catch (_) {}
  }

  Future<void> _vote(int i) async {
    if (widget.m['_pending'] == true) return;
    setState(() {
      if (_mine != null) _counts[_mine!] = (_counts[_mine!] ?? 1) - 1;
      _counts[i] = (_counts[i] ?? 0) + 1;
      _mine = i;
    });
    try {
      await _db.from('poll_votes').upsert({'message_id': _id, 'option': i}, onConflict: 'message_id,user_id');
    } catch (_) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.fg;
    final q = ((widget.m['body'] as String?) ?? '').replaceFirst('📊 ', '');
    final options = List<String>.from(((widget.m['poll'] as Map?)?['options'] as List?) ?? const []);
    final total = _counts.values.fold<int>(0, (a, b) => a + b);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 230, maxWidth: 290),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(Icons.bar_chart_rounded, size: 18, color: fg.withOpacity(0.8)),
          const SizedBox(width: 6),
          Text(t(context, 'attPoll').toUpperCase(), style: TextStyle(color: fg.withOpacity(0.7), fontSize: 11, letterSpacing: 1.2, fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 6),
        Text(q, style: TextStyle(color: fg, fontWeight: FontWeight.w800, fontSize: 17, height: 1.2)),
        const SizedBox(height: 10),
        for (var i = 0; i < options.length; i++)
          GestureDetector(
            onTap: () => _vote(i),
            child: Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: fg.withOpacity(0.08),
                border: Border.all(color: fg.withOpacity(_mine == i ? 0.9 : 0.25), width: _mine == i ? 1.8 : 1),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: Stack(children: [
                  Positioned.fill(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: AnimatedFractionallySizedBox(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.easeOutCubic,
                        widthFactor: total == 0 ? 0.0 : (_counts[i] ?? 0) / total,
                        heightFactor: 1,
                        child: Container(color: fg.withOpacity(0.22)),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                    child: Row(children: [
                      Icon(_mine == i ? Icons.check_circle : Icons.radio_button_unchecked, size: 20, color: fg.withOpacity(_mine == i ? 1 : 0.6)),
                      const SizedBox(width: 10),
                      Expanded(child: Text(options[i], style: TextStyle(color: fg, fontSize: 15))),
                      const SizedBox(width: 8),
                      Text(total == 0 ? '0%' : '${(((_counts[i] ?? 0) / total) * 100).round()}%',
                          style: TextStyle(color: fg, fontWeight: FontWeight.w800, fontSize: 13)),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
        Text('$total ${t(context, 'pollVotes')}  ·  ${t(context, 'pollTap')}', style: TextStyle(color: fg.withOpacity(0.65), fontSize: 11)),
      ]),
    );
  }
}

/// Poll creation page.
class _PollCreateScreen extends StatefulWidget {
  const _PollCreateScreen();
  @override
  State<_PollCreateScreen> createState() => _PollCreateScreenState();
}

class _PollCreateScreenState extends State<_PollCreateScreen> {
  final _q = TextEditingController();
  final List<TextEditingController> _opts = [TextEditingController(), TextEditingController()];

  void _create() {
    final options = [for (final c in _opts) if (c.text.trim().isNotEmpty) c.text.trim()];
    if (_q.text.trim().isEmpty || options.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'pollNeed'))));
      return;
    }
    Navigator.pop(context, {'q': _q.text.trim(), 'options': options});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: HC.bg,
        elevation: 0,
        title: Text(t(context, 'pollNew')),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: HC.cyan, foregroundColor: HC.onCyan),
              onPressed: _create,
              child: Text(t(context, 'send')),
            ),
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(t(context, 'pollQ'), style: TextStyle(color: HC.dim, fontSize: 12, letterSpacing: 1)),
        const SizedBox(height: 6),
        TextField(
          controller: _q,
          maxLines: 3,
          minLines: 1,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          decoration: InputDecoration(
            hintText: t(context, 'pollQHint'),
            filled: true,
            fillColor: HC.panel,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
          ),
        ),
        const SizedBox(height: 20),
        Text(t(context, 'pollOpts'), style: TextStyle(color: HC.dim, fontSize: 12, letterSpacing: 1)),
        const SizedBox(height: 6),
        for (var i = 0; i < _opts.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(children: [
              CircleAvatar(radius: 14, backgroundColor: HC.cyan.withOpacity(0.2), child: Text('${i + 1}', style: TextStyle(color: HC.cyan, fontSize: 13))),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _opts[i],
                  decoration: InputDecoration(
                    hintText: '${t(context, 'pollOpt')} ${i + 1}',
                    filled: true,
                    fillColor: HC.panel,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                  ),
                ),
              ),
              if (_opts.length > 2)
                IconButton(icon: Icon(Icons.remove_circle_outline, color: HC.red), onPressed: () => setState(() => _opts.removeAt(i))),
            ]),
          ),
        if (_opts.length < 6)
          TextButton.icon(
            onPressed: () => setState(() => _opts.add(TextEditingController())),
            icon: Icon(Icons.add, color: HC.cyan),
            label: Text(t(context, 'pollAdd'), style: TextStyle(color: HC.cyan)),
          ),
      ]),
    );
  }
}
