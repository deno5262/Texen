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
              Center(child: Text(_db.auth.currentUser?.email ?? '', style: const TextStyle(color: HC.dim))),
              const SizedBox(height: 8),
              const Divider(color: HC.border),
              ListTile(
                leading: const Icon(Icons.image_outlined, color: HC.cyan),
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
                leading: const Icon(Icons.person_outline, color: HC.cyan),
                title: Text(t(context, 'nameLabel')),
                subtitle: Text(name),
                onTap: () async {
                  final v = await promptText(context,
                      title: t(context, 'editName'), initial: name, hint: t(context, 'yourName'), maxLength: 40);
                  if (v != null && v.isNotEmpty) await _update({'display_name': v});
                },
              ),
              ListTile(
                leading: const Icon(Icons.info_outline, color: HC.cyan),
                title: Text(t(context, 'bio')),
                subtitle: Text(bio.isEmpty ? t(context, 'bioHint') : bio, style: const TextStyle(color: HC.dim)),
                onTap: () async {
                  final v = await promptText(context,
                      title: t(context, 'bio'), initial: bio, hint: t(context, 'bioHint'), maxLength: 160, multiline: true);
                  if (v != null) await _update({'bio': v.isEmpty ? null : v});
                },
              ),
              ListTile(
                leading: const Icon(Icons.sticky_note_2_outlined, color: HC.cyan),
                title: Text(t(context, 'note')),
                subtitle: Text(hasNote ? _p['note'] as String : t(context, 'noteHint'), style: const TextStyle(color: HC.dim)),
                trailing: hasNote
                    ? IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => _update({'note': null, 'note_at': null}))
                    : null,
                onTap: () async {
                  if (await editMyNote(context, current: hasNote ? _p['note'] as String? : null)) await _reload();
                },
              ),
            ]),
    );
  }
}
