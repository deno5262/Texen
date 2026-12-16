import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Global presence: who is online and who is typing, and (if permitted) with whom.
///
/// Each user tracks: { user_id, typing: bool, with_name: String? }
/// - `with_name` is only filled if the typer enabled "show_typing_name".
///   Otherwise observers just see "Typing with another".
class PresenceService extends ChangeNotifier {
  PresenceService._();
  static final instance = PresenceService._();

  RealtimeChannel? _channel;
  final Map<String, Map<String, dynamic>> _users = {};
  bool _typing = false;
  String? _withName;
  String? _conv;

  Map<String, dynamic>? stateOf(String userId) => _users[userId];
  bool isOnline(String userId) => _users.containsKey(userId);

  void start() {
    if (_channel != null) return;
    final supa = Supabase.instance.client;
    final me = supa.auth.currentUser;
    if (me == null) return;
    _channel = supa.channel('presence:global',
        opts: RealtimeChannelConfig(key: me.id));
    _channel!
        .onPresenceSync((_) {
          _users.clear();
          for (final s in _channel!.presenceState()) {
            for (final p in s.presences) {
              final id = p.payload['user_id'] as String?;
              if (id != null) _users[id] = Map<String, dynamic>.from(p.payload);
            }
          }
          notifyListeners();
        })
        .subscribe((status, _) async {
          if (status == RealtimeSubscribeStatus.subscribed) await _track();
        });
  }

  Future<void> _track() async {
    final me = Supabase.instance.client.auth.currentUser;
    if (me == null) return;
    await _channel?.track({'user_id': me.id, 'typing': _typing, 'with_name': _withName, 'conv': _conv});
  }

  /// Call while the local user types in a chat with [partnerName].
  Future<void> setTyping(bool typing, {String? partnerName, String? convId, required bool shareName}) async {
    final name = (typing && shareName) ? partnerName : null;
    final conv = typing ? convId : null;
    // only tell the server when something changed (not on every keystroke)
    if (typing == _typing && name == _withName && conv == _conv) return;
    _typing = typing;
    _withName = name;
    _conv = conv;
    await _track();
  }

  Future<void> stop() async {
    final ch = _channel;
    _channel = null;
    _users.clear();
    if (ch != null) await Supabase.instance.client.removeChannel(ch);
  }
}
