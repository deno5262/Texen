import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../widgets/hud.dart';
import 'profile_screens.dart';

final _db = Supabase.instance.client;

/// My own profile: photo, banner, name, bio and 24-hour note.
class MyProfileScreen extends StatefulWidget {
  const MyProfileScreen({super.key});
  @override
  State<MyProfileScreen> createState() => _MyProfileScreenState();
}

class _MyProfileScreenState extends State<MyProfileScreen> {
  Map<String, dynamic> _p = {};
  bool _loaded = false;
  String get _me => _db.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final p = await _db.from('profiles').select().eq('id', _me).single();
      if (mounted) setState(() { _p = Map<String, dynamic>.from(p); _loaded = true; });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  String _privLabel(String? v) =>
      t(context, v == 'friends' ? 'privFriends' : (v == 'me' ? 'privMe' : 'privPublic'));

  Future<void> _pickPrivacy(String column, String title) async {
    final cur = (_p[column] as String?) ?? 'public';
    final v = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          for (final o in const ['public', 'friends', 'me'])
            ListTile(
              leading: Icon(o == cur ? Icons.radio_button_checked : Icons.radio_button_off, color: HC.cyan),
              title: Text(_privLabel(o)),
              onTap: () => Navigator.pop(ctx, o),
            ),
        ]),
      ),
    );
    if (v != null && v != cur) await _update({column: v});
  }

  void _fail() {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'failed'))));
  }

  Future<void> _update(Map<String, dynamic> fields) async {
    try {
      await _db.from('profiles').update(fields).eq('id', _me);
      await _reload();
    } catch (_) {
      _fail();
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = (_p['display_name'] as String?) ?? '';
    final bio = (_p['bio'] as String?) ?? '';
    final hasNote = noteActive(_p);
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0, title: Text(t(context, 'editProfile'))),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              ProfileHeader(
                bannerUrl: _p['banner_url'] as String?,
                avatarUrl: _p['avatar_url'] as String?,
                name: name,
                onBanner: () async {
                  try {
                    final url = await pickAndUploadImage('banner', maxWidth: 1280);
                    if (url != null) await _update({'banner_url': url});
                  } catch (_) {
                    _fail();
                  }
                },
                onAvatar: () async {
                  try {
                    final url = await pickAndUploadImage('avatar', maxWidth: 512);
                    if (url != null) await _update({'avatar_url': url});
                  } catch (_) {
                    _fail();
                  }
                },
              ),
              const SizedBox(height: 8),
              Center(child: Text(name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800))),
              Center(child: Text(_db.auth.currentUser?.email ?? '', style: TextStyle(color: HC.dim))),
              const SizedBox(height: 8),
              Divider(color: HC.border),
              ListTile(
                leading: Icon(Icons.image_outlined, color: HC.cyan),
                title: Text(t(context, 'changeBanner')),
                onTap: () async {
                  try {
                    final url = await pickAndUploadImage('banner', maxWidth: 1280);
                    if (url != null) await _update({'banner_url': url});
                  } catch (_) {
                    _fail();
                  }
                },
              ),
              ListTile(
                leading: Icon(Icons.person_outline, color: HC.cyan),
                title: Text(t(context, 'nameLabel')),
                subtitle: Text(name),
                onTap: () async {
                  final v = await promptText(context,
                      title: t(context, 'editName'), initial: name, hint: t(context, 'yourName'), maxLength: 40);
                  if (v != null && v.isNotEmpty) await _update({'display_name': v});
                },
              ),
              ListTile(
                leading: Icon(Icons.info_outline, color: HC.cyan),
                title: Text(t(context, 'bio')),
                subtitle: Text(bio.isEmpty ? t(context, 'bioHint') : bio, style: TextStyle(color: HC.dim)),
                onTap: () async {
                  final v = await promptText(context,
                      title: t(context, 'bio'), initial: bio, hint: t(context, 'bioHint'), maxLength: 160, multiline: true);
                  if (v != null) await _update({'bio': v.isEmpty ? null : v});
                },
              ),
              ListTile(
                leading: Icon(Icons.sticky_note_2_outlined, color: HC.cyan),
                title: Text(t(context, 'note')),
                subtitle: Text(hasNote ? _p['note'] as String : t(context, 'noteHint'), style: TextStyle(color: HC.dim)),
                trailing: hasNote
                    ? IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => _update({'note': null, 'note_at': null}))
                    : null,
                onTap: () async {
                  if (await editMyNote(context, current: hasNote ? _p['note'] as String? : null)) await _reload();
                },
              ),
              Divider(color: HC.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(t(context, 'privSection'), style: TextStyle(color: HC.dim, fontWeight: FontWeight.w600)),
              ),
              ListTile(
                leading: Icon(Icons.people_outline, color: HC.cyan),
                title: Text(t(context, 'pFriends')),
                subtitle: Text(_privLabel(_p['privacy_friends'] as String?), style: TextStyle(color: HC.dim)),
                onTap: () => _pickPrivacy('privacy_friends', t(context, 'pFriends')),
              ),
              ListTile(
                leading: Icon(Icons.call_made, color: HC.cyan),
                title: Text(t(context, 'pSent')),
                subtitle: Text(_privLabel(_p['privacy_sent'] as String?), style: TextStyle(color: HC.dim)),
                onTap: () => _pickPrivacy('privacy_sent', t(context, 'pSent')),
              ),
              ListTile(
                leading: Icon(Icons.call_received, color: HC.cyan),
                title: Text(t(context, 'pReceived')),
                subtitle: Text(_privLabel(_p['privacy_received'] as String?), style: TextStyle(color: HC.dim)),
                onTap: () => _pickPrivacy('privacy_received', t(context, 'pReceived')),
              ),
            ]),
    );
  }
}
