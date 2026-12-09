import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/presence_service.dart';

final _db = Supabase.instance.client;

class ChatScreen extends StatefulWidget {
  final String conversationId;
  final Map<String, dynamic> other;
  const ChatScreen({super.key, required this.conversationId, required this.other});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<Map<String, dynamic>> _messages = []; // newest first
  RealtimeChannel? _msgCh;
  RealtimeChannel? _typingCh; // per-chat "Typing…" broadcast
  Timer? _stopTyping;
  bool _otherTypingHere = false;
  Timer? _otherTypingTimer;
  bool _shareName = false;

  String get _me => _db.auth.currentUser!.id;
  String get _otherId => widget.other['id'];
  String get _otherName => widget.other['display_name'];

  @override
  void initState() {
    super.initState();
    _init();
    PresenceService.instance.addListener(_refresh);
  }

  void _refresh() => mounted ? setState(() {}) : null;

  Future<void> _init() async {
    final prof = await _db.from('profiles').select('show_typing_name').eq('id', _me).single();
    _shareName = prof['show_typing_name'] == true;

    final rows = await _db
        .from('messages')
        .select()
        .eq('conversation_id', widget.conversationId)
        .order('created_at', ascending: false)
        .limit(100);
    if (!mounted) return;
    setState(() => _messages..clear()..addAll(List<Map<String, dynamic>>.from(rows)));
    _markSeen();

    _msgCh = _db
        .channel('msgs:${widget.conversationId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'messages',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'conversation_id', value: widget.conversationId),
          callback: (p) {
            final m = p.newRecord;
            if (_messages.any((x) => x['id'] == m['id'])) return;
            setState(() => _messages.insert(0, m));
            if (m['sender_id'] != _me) _markSeen();
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'messages',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'conversation_id', value: widget.conversationId),
          callback: (p) {
            final i = _messages.indexWhere((x) => x['id'] == p.newRecord['id']);
            if (i >= 0) setState(() => _messages[i] = p.newRecord);
          },
        )
        .subscribe();

    _typingCh = _db.channel('typing:${widget.conversationId}');
    _typingCh!
        .onBroadcast(
            event: 'typing',
            callback: (payload) {
              if (payload['user_id'] == _me) return;
              _otherTypingTimer?.cancel();
              setState(() => _otherTypingHere = payload['typing'] == true);
              _otherTypingTimer = Timer(const Duration(seconds: 4), () {
                if (mounted) setState(() => _otherTypingHere = false);
              });
            })
        .subscribe();
  }

  Future<void> _markSeen() async {
    await _db
        .from('messages')
        .update({'seen_at': DateTime.now().toUtc().toIso8601String()})
        .eq('conversation_id', widget.conversationId)
        .neq('sender_id', _me)
        .isFilter('seen_at', null);
  }

  void _onChanged(String text) {
    final typing = text.isNotEmpty;
    _typingCh?.sendBroadcastMessage(event: 'typing', payload: {'user_id': _me, 'typing': typing});
    PresenceService.instance.setTyping(typing, partnerName: _otherName, shareName: _shareName);
    _stopTyping?.cancel();
    _stopTyping = Timer(const Duration(seconds: 3), () {
      _typingCh?.sendBroadcastMessage(event: 'typing', payload: {'user_id': _me, 'typing': false});
      PresenceService.instance.setTyping(false, shareName: _shareName);
    });
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    _onChanged('');
    final row = await _db.from('messages').insert({
      'conversation_id': widget.conversationId,
      'sender_id': _me,
      'body': text,
    }).select('id').single();
    // Ask the server to push-notify the other person (never blocks or breaks sending)
    _db.functions.invoke('send-push', body: {'message_id': row['id']}).catchError((_) => FunctionResponse(status: 0));
  }

  /// Subtitle under the contact's name in the app bar.
  String _status() {
    if (_otherTypingHere) return 'Typing…';
    final s = PresenceService.instance.stateOf(_otherId);
    if (s == null) return 'Offline';
    if (s['typing'] == true) {
      final name = s['with_name'] as String?;
      return name != null ? 'Typing with $name…' : 'Typing with another…';
    }
    return 'Active now';
  }

  @override
  void dispose() {
    PresenceService.instance.removeListener(_refresh);
    PresenceService.instance.setTyping(false, shareName: _shareName);
    _stopTyping?.cancel();
    _otherTypingTimer?.cancel();
    if (_msgCh != null) _db.removeChannel(_msgCh!);
    if (_typingCh != null) _db.removeChannel(_typingCh!);
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          CircleAvatar(child: Text(_otherName[0].toUpperCase())),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_otherName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              Text(_status(), style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        ]),
      ),
      body: Column(children: [
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            reverse: true,
            padding: const EdgeInsets.all(12),
            itemCount: _messages.length,
            itemBuilder: (_, i) {
              final m = _messages[i];
              final mine = m['sender_id'] == _me;
              final isLastMine = mine && _messages.indexWhere((x) => x['sender_id'] == _me) == i;
              return Align(
                alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  children: [
                    Container(
                      margin: const EdgeInsets.symmetric(vertical: 3),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                      constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
                      decoration: BoxDecoration(
                        color: mine ? cs.primary : cs.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(m['body'], style: TextStyle(color: mine ? cs.onPrimary : cs.onSurface, fontSize: 16)),
                    ),
                    if (isLastMine)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          m['seen_at'] != null ? 'Seen ${DateFormat.jm().format(DateTime.parse(m['seen_at']).toLocal())}' : 'Sent',
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  onChanged: _onChanged,
                  minLines: 1,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    hintText: 'Message',
                    filled: true,
                    fillColor: cs.surfaceContainerHighest,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                  ),
                ),
              ),
              IconButton(icon: Icon(Icons.send_rounded, color: cs.primary), onPressed: _send),
            ]),
          ),
        ),
      ]),
    );
  }
}
