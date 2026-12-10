import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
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
      title: t(context, 'yourNote'), initial: current ?? '', hint: t(context, 'noteHint'), maxLength: 60);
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
              border: const Border(bottom: BorderSide(color: HC.border)),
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
                  decoration: const BoxDecoration(shape: BoxShape.circle, color: HC.bg),
                  child: Avatar(url: avatarUrl, name: name, radius: 46, group: group),
                ),
                if (onAvatar != null)
                  Positioned(
                    right: 2,
                    bottom: 2,
                    child: CircleAvatar(
                        radius: 15,
                        backgroundColor: HC.cyan,
                        child: const Icon(Icons.camera_alt, size: 16, color: HC.onCyan)),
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await _db.from('profiles').select().eq('id', widget.userId).single();
      final b = await ChatListRepo.myBlocks();
      if (mounted) {
        setState(() {
          _p = Map<String, dynamic>.from(p);
          _blocked = b[widget.userId]?['blocked'] == true;
        });
      }
    } catch (_) {}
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
                Center(child: Text(p['display_name'] as String, style: const TextStyle(color: HC.dim))),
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
              const Divider(color: HC.border),
              ListTile(
                leading: const Icon(Icons.badge_outlined, color: HC.cyan),
                title: Text(t(context, 'setNickname')),
                subtitle: Nick.map[widget.userId] == null ? null : Text(Nick.map[widget.userId]!),
                onTap: _nickname,
              ),
              ListTile(
                leading: Icon(_blocked ? Icons.lock_open : Icons.block, color: HC.red),
                title: Text(t(context, _blocked ? 'unblock' : 'block'), style: const TextStyle(color: HC.red)),
                onTap: () async {
                  await ChatListRepo.setBlock(widget.userId, blocked: !_blocked);
                  _load();
                },
              ),
            ]),
    );
  }
}
