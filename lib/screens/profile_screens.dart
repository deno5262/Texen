import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../services/dm_service.dart';
import '../models.dart';
import '../services/chat_list_repo.dart';
import '../services/media_service.dart';
import '../widgets/hud.dart';

final _db = Supabase.instance.client;

/// Small text prompt. Returns the new text, or null when cancelled.
Future<String?> promptText(
  BuildContext context, {
  required String title,
  String initial = '',
  String hint = '',
  int maxLength = 60,
  bool multiline = false,
}) async {
  final c = TextEditingController(text: initial);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: HC.panel,
      title: Text(title),
      content: HudField(
        controller: c,
        hint: hint,
        autofocus: true,
        minLines: 1,
        maxLines: multiline ? 5 : 1,
        capitalization: TextCapitalization.sentences,
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t(context, 'cancel'))),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t(context, 'save'))),
      ],
    ),
  );
  final v = c.text.trim();
  c.dispose();
  if (ok != true) return null;
  return v.length > maxLength ? v.substring(0, maxLength) : v;
}

/// Picks a photo, uploads it to the public `avatars` bucket and returns its URL (or null).
Future<String?> pickAndUploadImage(String fileName, {double maxWidth = 1280}) async {
  final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: maxWidth, imageQuality: 82);
  if (x == null) return null;
  final bytes = await x.readAsBytes();
  final me = _db.auth.currentUser!.id;
  final path = '$me/$fileName.jpg';
  await Media.upload('avatars', path, bytes, 'image/jpeg', upsert: true);
  return '${_db.storage.from('avatars').getPublicUrl(path)}?v=${DateTime.now().millisecondsSinceEpoch}';
}

bool noteActive(Map<String, dynamic> p) {
  final n = p['note'] as String?;
  final at = p['note_at'] as String?;
  if (n == null || n.isEmpty || at == null) return false;
  return DateTime.parse(at).isAfter(DateTime.now().toUtc().subtract(const Duration(hours: 24)));
}

/// Edits my 24-hour note. Returns true when something changed.
Future<bool> editMyNote(BuildContext context, {String? current}) async {
  final v = await promptText(context,
      title: t(context, 'yourNote'), initial: current ?? '', hint: t(context, 'noteHint'), maxLength: 200, multiline: true);
  if (v == null) return false;
  try {
    await _db.from('profiles').update({
      'note': v.isEmpty ? null : v,
      'note_at': v.isEmpty ? null : DateTime.now().toUtc().toIso8601String(),
    }).eq('id', _db.auth.currentUser!.id);
    return true;
  } catch (_) {
    return false;
  }
}

class ProfileHeader extends StatelessWidget {
  final String? bannerUrl;
  final String? avatarUrl;
  final String name;
  final bool group;
  final VoidCallback? onBanner;
  final VoidCallback? onAvatar;
  const ProfileHeader({
    super.key,
    this.bannerUrl,
    this.avatarUrl,
    required this.name,
    this.group = false,
    this.onBanner,
    this.onAvatar,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 200,
      child: Stack(clipBehavior: Clip.none, children: [
        GestureDetector(
          onTap: onBanner,
          child: Container(
            height: 150,
            width: double.infinity,
            decoration: BoxDecoration(
              color: HC.panel,
              border: Border(bottom: BorderSide(color: HC.border)),
              image: (bannerUrl != null && bannerUrl!.isNotEmpty)
                  ? DecorationImage(image: NetworkImage(bannerUrl!), fit: BoxFit.cover)
                  : null,
            ),
            child: (bannerUrl == null || bannerUrl!.isEmpty)
                ? (onBanner != null
                    ? Center(child: Icon(Icons.add_photo_alternate_outlined, color: HC.dim.withOpacity(0.8), size: 36))
                    : null)
                : null,
          ),
        ),
        if (onBanner != null)
          Positioned(
            right: 10,
            top: 10,
            child: CircleAvatar(
                radius: 16,
                backgroundColor: Colors.black54,
                child: const Icon(Icons.camera_alt, size: 16, color: Colors.white)),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Center(
            child: GestureDetector(
              onTap: onAvatar,
              child: Stack(children: [
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(shape: BoxShape.circle, color: HC.bg),
                  child: Avatar(url: avatarUrl, name: name, radius: 46, group: group),
                ),
                if (onAvatar != null)
                  Positioned(
                    right: 2,
                    bottom: 2,
                    child: CircleAvatar(
                        radius: 15,
                        backgroundColor: HC.cyan,
                        child: Icon(Icons.camera_alt, size: 16, color: HC.onCyan)),
                  ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Another person's profile: banner, photo, bio, note, nickname, block.
class ProfileScreen extends StatefulWidget {
  final String userId;
  const ProfileScreen({super.key, required this.userId});
  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Map<String, dynamic>? _p;
  bool _blocked = false;
  Map<String, dynamic>? _stats;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await _db.from('profiles').select().eq('id', widget.userId).single();
      final b = await ChatListRepo.myBlocks();
      try {
        final st = await _db.rpc('friend_stats', params: {'uid': widget.userId});
        _stats = Map<String, dynamic>.from(st as Map);
      } catch (_) {}
      if (mounted) {
        setState(() {
          _p = Map<String, dynamic>.from(p);
          _blocked = b[widget.userId]?['blocked'] == true;
        });
      }
    } catch (_) {}
  }

  Future<void> _addFriend() async {
    try {
      await _db.from('friendships').insert({'requester': _db.auth.currentUser!.id, 'addressee': widget.userId});
    } catch (_) {}
    _load();
  }

  Widget _stat(String label, dynamic v) => Expanded(
        child: Column(children: [
          Text(v == null ? '—' : '$v', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(label, textAlign: TextAlign.center, style: TextStyle(color: HC.dim, fontSize: 11)),
        ]),
      );

  Widget _friendBlock() {
    final st = _stats;
    if (st == null) return const SizedBox.shrink();
    final rel = st['relation'] as String? ?? 'none';
    Widget chip;
    if (rel == 'friend') {
      chip = Chip(
        avatar: Icon(Icons.check_circle, color: HC.green, size: 18),
        label: Text(t(context, 'isFriend')),
        backgroundColor: HC.panel,
      );
    } else if (rel == 'sent') {
      chip = Chip(label: Text(t(context, 'requested')), backgroundColor: HC.panel);
    } else if (rel == 'received') {
      chip = Chip(label: Text(t(context, 'wantsToBeFriend')), backgroundColor: HC.panel);
    } else if (rel == 'none') {
      chip = ActionChip(
        avatar: Icon(Icons.add, color: HC.onCyan, size: 18),
        label: Text(t(context, 'addFriend'), style: TextStyle(color: HC.onCyan)),
        backgroundColor: HC.cyan,
        onPressed: _addFriend,
      );
    } else {
      chip = const SizedBox.shrink();
    }
    return Column(children: [
      Center(child: chip),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Row(children: [
          _stat(t(context, 'pFriends'), st['friends']),
          _stat(t(context, 'pSent'), st['sent']),
          _stat(t(context, 'pReceived'), st['received']),
        ]),
      ),
    ]);
  }

  Future<void> _nickname() async {
    final v = await promptText(context,
        title: t(context, 'setNickname'), initial: Nick.map[widget.userId] ?? '', hint: t(context, 'nickname'), maxLength: 40);
    if (v == null) return;
    await Nick.set(widget.userId, v.isEmpty ? null : v);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0, title: Text(t(context, 'profile'))),
      body: p == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              ProfileHeader(
                bannerUrl: p['banner_url'] as String?,
                avatarUrl: p['avatar_url'] as String?,
                name: p['display_name'] as String,
              ),
              const SizedBox(height: 8),
              Center(
                child: Text(Nick.of(p), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
              ),
              if (Nick.map[widget.userId] != null)
                Center(child: Text(p['display_name'] as String, style: TextStyle(color: HC.dim))),
              const SizedBox(height: 10),
              _friendBlock(),
              const SizedBox(height: 10),
              if (noteActive(p))
                Center(
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 24),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: HC.panel,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: HC.border),
                    ),
                    child: Text(p['note'] as String, textAlign: TextAlign.center),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                child: Text(
                  ((p['bio'] as String?)?.isNotEmpty ?? false) ? p['bio'] as String : t(context, 'noBio'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: ((p['bio'] as String?)?.isNotEmpty ?? false) ? HC.text : HC.dim),
                ),
              ),
              Divider(color: HC.border),
              ListTile(
                leading: Icon(Icons.badge_outlined, color: HC.cyan),
                title: Text(t(context, 'setNickname')),
                subtitle: Nick.map[widget.userId] == null ? null : Text(Nick.map[widget.userId]!),
                onTap: _nickname,
              ),
              ListTile(
                leading: Icon(_blocked ? Icons.lock_open : Icons.block, color: HC.red),
                title: Text(t(context, _blocked ? 'unblock' : 'block'), style: TextStyle(color: HC.red)),
                onTap: () async {
                  await ChatListRepo.setBlock(widget.userId, blocked: !_blocked);
                  _load();
                },
              ),
            ]),
    );
  }
}


/// Opens a note: everyone can read it whole, react to it or answer it in the inbox.
/// The owner sees who reacted and can edit or delete it. Returns true if my note changed.
Future<bool> showNoteSheet(BuildContext context, Map<String, dynamic> owner) async {
  final me = _db.auth.currentUser!.id;
  final ownerId = owner['id'] as String;
  final mine = ownerId == me;
  final note = (owner['note'] as String?) ?? '';
  final reply = TextEditingController();
  var changed = false;
  String? myReaction;
  List<Map<String, dynamic>> reactions = [];
  try {
    final rows = await _db
        .from('note_reactions')
        .select('user_id, emoji, profiles!note_reactions_user_id_fkey(*)')
        .eq('note_owner', ownerId);
    reactions = List<Map<String, dynamic>>.from(rows);
    for (final r in reactions) {
      if (r['user_id'] == me) myReaction = r['emoji'] as String;
    }
  } catch (_) {}
  if (!context.mounted) return false;
  const emojis = ['❤️', '😂', '😮', '😢', '👍', '🔥'];

  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: HC.panel,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Avatar(url: owner['avatar_url'] as String?, name: (owner['display_name'] as String?) ?? '?', radius: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(mine ? t(ctx, 'yourNote') : Nick.of(owner),
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                ),
              ]),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: HC.cyan.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: HC.cyan.withOpacity(0.5)),
                ),
                child: SelectableText(note, style: const TextStyle(fontSize: 17, height: 1.3)),
              ),
              const SizedBox(height: 14),
              if (mine) ...[
                Text('${t(ctx, 'noteReactions')} (${reactions.length})',
                    style: TextStyle(color: HC.dim, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                if (reactions.isEmpty) Text(t(ctx, 'noteNoReactions'), style: TextStyle(color: HC.dim)),
                for (final r in reactions)
                  Builder(builder: (_) {
                    final p = Map<String, dynamic>.from((r['profiles'] ?? {}) as Map);
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Avatar(url: p['avatar_url'] as String?, name: (p['display_name'] as String?) ?? '?', radius: 18),
                      title: Text(Nick.of(p)),
                      trailing: Text(r['emoji'] as String, style: const TextStyle(fontSize: 22)),
                    );
                  }),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.edit_outlined),
                      label: Text(t(ctx, 'edit')),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        if (await editMyNote(context, current: note)) changed = true;
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: Icon(Icons.delete_outline, color: HC.red),
                      label: Text(t(ctx, 'noteDelete'), style: TextStyle(color: HC.red)),
                      onPressed: () async {
                        try {
                          await _db.from('profiles').update({'note': null, 'note_at': null}).eq('id', me);
                          changed = true;
                        } catch (_) {}
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                    ),
                  ),
                ]),
              ] else ...[
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  for (final e in emojis)
                    GestureDetector(
                      onTap: () async {
                        final off = myReaction == e;
                        setS(() => myReaction = off ? null : e);
                        try {
                          if (off) {
                            await _db.from('note_reactions').delete().eq('note_owner', ownerId).eq('user_id', me);
                          } else {
                            await _db.from('note_reactions').upsert(
                                {'note_owner': ownerId, 'user_id': me, 'emoji': e},
                                onConflict: 'note_owner,user_id');
                            sendDm(ownerId, '📝 ${t(ctx, 'noteReacted')} $e').catchError((_) => '');
                          }
                        } catch (_) {}
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: myReaction == e ? HC.cyan.withOpacity(0.25) : Colors.transparent,
                          border: Border.all(color: myReaction == e ? HC.cyan : Colors.transparent),
                        ),
                        child: Text(e, style: const TextStyle(fontSize: 28)),
                      ),
                    ),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: HudField(controller: reply, hint: t(ctx, 'noteReplyHint'), pill: true),
                  ),
                  IconButton(
                    icon: Icon(Icons.send_rounded, color: HC.cyan),
                    onPressed: () async {
                      final txt = reply.text.trim();
                      if (txt.isEmpty) return;
                      reply.clear();
                      try {
                        final short = note.length > 60 ? '${note.substring(0, 60)}…' : note;
                        await sendDm(ownerId, '📝 ${t(ctx, 'noteReplied')} “$short”\n$txt');
                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(ctx, 'sSent'))));
                        }
                      } catch (_) {
                        if (ctx.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(ctx, 'failed'))));
                      }
                    },
                  ),
                ]),
              ],
            ]),
          ),
        ),
      );
    }),
  );
  reply.dispose();
  return changed;
}
