import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:record/record.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/fx.dart';
import '../services/media_service.dart';
import '../services/presence_service.dart';
import '../widgets/hud.dart';

final _db = Supabase.instance.client;

class ChatScreen extends StatefulWidget {
  final ConvInfo info;
  const ChatScreen({super.key, required this.info});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<Map<String, dynamic>> _messages = []; // newest first
  Map<String, List<Map<String, dynamic>>> _reactions = {};

  RealtimeChannel? _msgCh;
  RealtimeChannel? _typingCh;
  RealtimeChannel? _reactCh;
  Timer? _stopTyping;
  final Map<String, Timer> _typers = {};
  final Map<String, String> _typerNames = {};
  bool _shareName = false;
  bool _loadingOlder = false;
  bool _hasMore = true;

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
    _init();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _snack(String key) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, key))));
  }

  Future<void> _init() async {
    try {
      final prof = await _db.from('profiles').select('show_typing_name').eq('id', _me).single();
      _shareName = prof['show_typing_name'] == true;
    } catch (_) {}
    await _loadMessages();
    await _loadReactions();
    _markRead();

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
      });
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
    final now = DateTime.now().toUtc().toIso8601String();
    try {
      await _db
          .from('conversation_members')
          .update({'last_read_at': now})
          .eq('conversation_id', _info.id)
          .eq('user_id', _me);
      if (!_info.isGroup) {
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
    final typing = text.isNotEmpty;
    _typingCh?.sendBroadcastMessage(
        event: 'typing', payload: {'user_id': _me, 'name': _myName, 'typing': typing});
    PresenceService.instance.setTyping(typing, partnerName: _info.title(_me), shareName: _shareName);
    _stopTyping?.cancel();
    if (typing) {
      _stopTyping = Timer(const Duration(seconds: 3), () {
        _typingCh?.sendBroadcastMessage(
            event: 'typing', payload: {'user_id': _me, 'name': _myName, 'typing': false});
        PresenceService.instance.setTyping(false, shareName: _shareName);
      });
    }
  }

  String _status() {
    if (_typerNames.isNotEmpty) {
      if (!_info.isGroup) return t(context, 'typingDots');
      return t(context, 'isTyping').replaceAll('{n}', _typerNames.values.first);
    }
    if (_info.isGroup) return '${_info.members.length} ${t(context, 'members')}';
    final other = _info.other(_me)?['id'] as String?;
    final s = other == null ? null : PresenceService.instance.stateOf(other);
    if (s == null) return t(context, 'offline');
    if (s['typing'] == true) {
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
    try {
      final row = await _db
          .from('messages')
          .insert({'conversation_id': _info.id, 'sender_id': _me, ...fields})
          .select()
          .single();
      _addMessage(Map<String, dynamic>.from(row));
      _db.functions
          .invoke('send-push', body: {'message_id': row['id']})
          .catchError((_) => FunctionResponse(status: 0));
    } catch (_) {
      _snack('failed');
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
    await _insert({'kind': 'text', 'body': text, if (reply != null) 'reply_to': reply['id']});
  }

  Future<void> _sendLike() => _insert({'kind': 'text', 'body': '👍'});

  Future<void> _sendImage() async {
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 80);
      if (x == null) return;
      final bytes = await x.readAsBytes();
      final path = '${_info.id}/${DateTime.now().microsecondsSinceEpoch}.jpg';
      await Media.upload('chat-media', path, bytes, x.mimeType ?? 'image/jpeg');
      await _insert({'kind': 'image', 'body': '📷 Photo', 'media_url': path});
    } catch (_) {
      _snack('failed');
    }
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

  Future<void> _rm(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
  }

  Future<void> _stopRecording({required bool send}) async {
    _recTimer?.cancel();
    final secs = _recSecs;
    String? path;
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
      await _insert({'kind': 'voice', 'body': '🎤 Voice message', 'media_url': up, 'duration_ms': secs * 1000});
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

  void _showMenu(Map<String, dynamic> m) {
    Fx.tap();
    final mine = m['sender_id'] == _me;
    final isText = m['kind'] == 'text';
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              for (final e in ['👍', '❤️', '😂', '😮', '😢', '😡'])
                GestureDetector(
                  onTap: () {
                    Navigator.pop(ctx);
                    _react(m['id'] as String, e);
                  },
                  child: Text(e, style: const TextStyle(fontSize: 30)),
                ),
            ]),
          ),
          ListTile(
            leading: const Icon(Icons.reply, color: HC.cyan),
            title: Text(t(context, 'reply')),
            onTap: () {
              Navigator.pop(ctx);
              setState(() {
                _replyTo = m;
                _editing = null;
              });
            },
          ),
          if (isText)
            ListTile(
              leading: const Icon(Icons.copy, color: HC.cyan),
              title: Text(t(context, 'copy')),
              onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: m['body'] as String));
                _snack('copied');
              },
            ),
          if (mine && isText)
            ListTile(
              leading: const Icon(Icons.edit, color: HC.cyan),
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
          if (mine)
            ListTile(
              leading: const Icon(Icons.delete_outline, color: HC.red),
              title: Text(t(context, 'unsend'), style: const TextStyle(color: HC.red)),
              onTap: () {
                Navigator.pop(ctx);
                _unsend(m);
              },
            ),
        ]),
      ),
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
          for (final p in _info.members)
            ListTile(
              leading: Avatar(
                  url: p['avatar_url'] as String?,
                  name: p['display_name'] as String,
                  online: PresenceService.instance.isOnline(p['id'] as String)),
              title: Text(p['display_name'] as String),
            ),
          if (_info.isGroup)
            ListTile(
              leading: const Icon(Icons.exit_to_app, color: HC.red),
              title: Text(t(context, 'leaveGroup'), style: const TextStyle(color: HC.red)),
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
    PresenceService.instance.removeListener(_refresh);
    PresenceService.instance.setTyping(false, shareName: _shareName);
    _stopTyping?.cancel();
    _recTimer?.cancel();
    for (final tm in _typers.values) {
      tm.cancel();
    }
    if (_msgCh != null) _db.removeChannel(_msgCh!);
    if (_typingCh != null) _db.removeChannel(_typingCh!);
    if (_reactCh != null) _db.removeChannel(_reactCh!);
    _player.dispose();
    _recorder.dispose();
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
          onTap: _showInfo,
          child: Row(children: [
            _info.isGroup
                ? const CircleAvatar(backgroundColor: HC.border, child: Icon(Icons.groups, color: HC.cyan))
                : Avatar(
                    url: _info.avatar(_me),
                    name: title,
                    online: PresenceService.instance.isOnline(_info.other(_me)?['id'] as String? ?? '')),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                Text(_status(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12, color: _typerNames.isNotEmpty ? HC.cyan : HC.dim)),
              ]),
            ),
          ]),
        ),
        actions: [IconButton(icon: const Icon(Icons.info_outline), onPressed: _showInfo)],
      ),
      body: Column(children: [
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            reverse: true,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            itemCount: _messages.length,
            itemBuilder: (_, i) => _row(i),
          ),
        ),
        SafeArea(top: false, child: _inputBar()),
      ]),
    );
  }

  Widget _row(int i) {
    final m = _messages[i];
    final created = DateTime.parse(m['created_at'] as String).toLocal();
    final older = i + 1 < _messages.length ? DateTime.parse(_messages[i + 1]['created_at'] as String).toLocal() : null;
    final showDay = older == null || older.year != created.year || older.month != created.month || older.day != created.day;
    return Column(children: [
      if (showDay)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(_dayLabel(created), style: const TextStyle(color: HC.dim, fontSize: 12)),
        ),
      _bubble(i, m, created),
    ]);
  }

  Widget _bubble(int i, Map<String, dynamic> m, DateTime created) {
    final mine = m['sender_id'] == _me;
    final deleted = m['deleted_at'] != null;
    final group = _info.isGroup;
    final sender = _info.member(m['sender_id'] as String);
    final senderName = (sender?['display_name'] as String?) ?? '';
    final fg = mine ? HC.onCyan : HC.text;
    final isLastMine = mine && _messages.indexWhere((x) => x['sender_id'] == _me) == i;
    final maxW = MediaQuery.of(context).size.width * 0.74;

    Widget content;
    if (deleted) {
      content = Text(t(context, 'removed'),
          style: TextStyle(color: fg.withOpacity(0.7), fontStyle: FontStyle.italic));
    } else if (m['kind'] == 'image') {
      content = _SignedImage(path: m['media_url'] as String);
    } else if (m['kind'] == 'voice') {
      content = _voiceTile(m, fg);
    } else {
      content = Text(m['body'] as String, style: TextStyle(color: fg, fontSize: 16));
    }

    Widget? quote;
    if (m['reply_to'] != null && !deleted) {
      final orig = _messages.where((x) => x['id'] == m['reply_to']).firstOrNull;
      final who = orig == null ? '' : ((_info.member(orig['sender_id'] as String)?['display_name'] as String?) ?? '');
      quote = Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        decoration: BoxDecoration(
          color: fg.withOpacity(0.12),
          border: Border(left: BorderSide(color: fg.withOpacity(0.7), width: 3)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (who.isNotEmpty)
            Text(who, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.bold)),
          Text(orig == null ? '…' : _previewText(orig),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg.withOpacity(0.85), fontSize: 13)),
        ]),
      );
    }

    final bubble = Container(
      constraints: BoxConstraints(maxWidth: maxW),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      decoration: BoxDecoration(
        color: deleted ? Colors.transparent : (mine ? HC.cyan : HC.panel),
        border: Border.all(color: deleted ? HC.border : (mine ? HC.cyan : HC.border)),
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(mine ? 16 : 4),
          bottomRight: Radius.circular(mine ? 4 : 16),
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
        if (quote != null) Align(alignment: Alignment.centerLeft, child: quote),
        Align(alignment: Alignment.centerLeft, child: content),
        const SizedBox(height: 3),
        Text(
          '${m['edited_at'] != null && !deleted ? '${t(context, 'edited')} · ' : ''}${DateFormat.jm().format(created)}',
          style: TextStyle(color: fg.withOpacity(0.6), fontSize: 10),
        ),
      ]),
    );

    final reacts = _reactions[m['id']] ?? [];
    final counts = <String, int>{};
    for (final r in reacts) {
      counts[r['emoji'] as String] = (counts[r['emoji']] ?? 0) + 1;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!mine && group)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Avatar(url: sender?['avatar_url'] as String?, name: senderName, radius: 14),
            ),
          Flexible(
            child: Column(
              crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (!mine && group)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 2),
                    child: Text(senderName, style: const TextStyle(color: HC.dim, fontSize: 11)),
                  ),
                GestureDetector(onLongPress: deleted ? null : () => _showMenu(m), child: bubble),
                if (counts.isNotEmpty && !deleted)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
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
                            child: Text(e.value > 1 ? '${e.key} ${e.value}' : e.key,
                                style: const TextStyle(fontSize: 13)),
                          ),
                        ),
                    ]),
                  ),
                if (isLastMine && !group)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, right: 4),
                    child: Text(
                      m['seen_at'] != null
                          ? '${t(context, 'seen')} ${DateFormat.jm().format(DateTime.parse(m['seen_at'] as String).toLocal())}'
                          : t(context, 'sent'),
                      style: const TextStyle(color: HC.dim, fontSize: 11),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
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
          child: LinearProgressIndicator(value: progress, color: fg, backgroundColor: fg.withOpacity(0.25)),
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
        border: const Border(left: BorderSide(color: HC.cyan, width: 3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(children: [
        Icon(icon, color: HC.cyan, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(color: HC.cyan, fontSize: 12, fontWeight: FontWeight.bold)),
            Text(body, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: HC.dim, fontSize: 13)),
          ]),
        ),
        IconButton(icon: const Icon(Icons.close, size: 18), onPressed: onClose),
      ]),
    );
  }

  Widget _inputBar() {
    if (_recording) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
        child: Row(children: [
          IconButton(icon: const Icon(Icons.delete_outline, color: HC.red), onPressed: () => _stopRecording(send: false)),
          const Icon(Icons.fiber_manual_record, color: HC.red, size: 14),
          const SizedBox(width: 8),
          Text(_mmss(_recSecs), style: const TextStyle(fontSize: 16)),
          const SizedBox(width: 12),
          Text(t(context, 'recording'), style: const TextStyle(color: HC.dim)),
          const Spacer(),
          IconButton(icon: const Icon(Icons.send_rounded, color: HC.cyan), onPressed: () => _stopRecording(send: true)),
        ]),
      );
    }
    final hasText = _input.text.trim().isNotEmpty;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (_replyTo != null)
        _banner(
          Icons.reply,
          '${t(context, 'replyingTo')} ${_replyTo!['sender_id'] == _me ? t(context, 'you') : ((_info.member(_replyTo!['sender_id'] as String)?['display_name'] as String?) ?? '')}',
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
          if (!hasText) ...[
            IconButton(icon: const Icon(Icons.image_outlined, color: HC.cyan), onPressed: _sendImage),
            IconButton(icon: const Icon(Icons.mic_none, color: HC.cyan), onPressed: _startRecording),
          ],
          Expanded(
            child: HudField(
              controller: _input,
              hint: t(context, 'message'),
              pill: true,
              minLines: 1,
              maxLines: 5,
              capitalization: TextCapitalization.sentences,
              onChanged: _onChanged,
            ),
          ),
          if (hasText)
            IconButton(icon: const Icon(Icons.send_rounded, color: HC.cyan), onPressed: _sendText)
          else
            IconButton(icon: const Icon(Icons.thumb_up_alt, color: HC.cyan), onPressed: _sendLike),
        ]),
      ),
    ]);
  }
}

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
