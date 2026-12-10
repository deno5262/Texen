import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../services/fx.dart';
import '../services/push_service.dart';
import '../widgets/hud.dart';
import 'profile_screens.dart';

final _db = Supabase.instance.client;

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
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
      if (mounted) {
        setState(() {
          _p = Map<String, dynamic>.from(p);
          _loaded = true;
        });
      }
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

  Future<void> _changePhoto() async {
    try {
      final url = await pickAndUploadImage('avatar', maxWidth: 512);
      if (url != null) await _update({'avatar_url': url});
    } catch (_) {
      _fail();
    }
  }

  Future<void> _changeBanner() async {
    try {
      final url = await pickAndUploadImage('banner', maxWidth: 1280);
      if (url != null) await _update({'banner_url': url});
    } catch (_) {
      _fail();
    }
  }

  Future<void> _editName() async {
    final v = await promptText(context,
        title: t(context, 'editName'), initial: (_p['display_name'] as String?) ?? '', hint: t(context, 'yourName'), maxLength: 40);
    if (v != null && v.isNotEmpty) await _update({'display_name': v});
  }

  Future<void> _editBio() async {
    final v = await promptText(context,
        title: t(context, 'bio'), initial: (_p['bio'] as String?) ?? '', hint: t(context, 'bioHint'), maxLength: 160, multiline: true);
    if (v != null) await _update({'bio': v.isEmpty ? null : v});
  }

  Future<void> _editNote() async {
    final cur = noteActive(_p) ? _p['note'] as String? : null;
    if (await editMyNote(context, current: cur)) await _reload();
  }

  Future<void> _pickPreview() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) {
        final cur = (_p['notif_preview'] as String?) ?? 'full';
        Widget opt(String value, String label) => ListTile(
              leading: Icon(cur == value ? Icons.radio_button_checked : Icons.radio_button_off, color: HC.cyan),
              title: Text(label),
              onTap: () => Navigator.pop(ctx, value),
            );
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(t(context, 'notifPreview'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            opt('full', t(context, 'notifFull')),
            opt('name', t(context, 'notifName')),
            opt('hidden', t(context, 'notifHidden')),
          ]),
        );
      },
    );
    if (choice != null) await _update({'notif_preview': choice});
  }

  String _previewLabel() {
    switch ((_p['notif_preview'] as String?) ?? 'full') {
      case 'name':
        return t(context, 'notifName');
      case 'hidden':
        return t(context, 'notifHidden');
      default:
        return t(context, 'notifFull');
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = (_p['display_name'] as String?) ?? '';
    final bio = (_p['bio'] as String?) ?? '';
    final hasNote = noteActive(_p);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(t(context, 'settings')),
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              ProfileHeader(
                bannerUrl: _p['banner_url'] as String?,
                avatarUrl: _p['avatar_url'] as String?,
                name: name,
                onBanner: _changeBanner,
                onAvatar: _changePhoto,
              ),
              const SizedBox(height: 8),
              Center(child: Text(name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800))),
              Center(child: Text(_db.auth.currentUser?.email ?? '', style: const TextStyle(color: HC.dim))),
              const SizedBox(height: 8),
              const Divider(color: HC.border),
              ListTile(
                leading: const Icon(Icons.person_outline, color: HC.cyan),
                title: Text(t(context, 'nameLabel')),
                subtitle: Text(name),
                onTap: _editName,
              ),
              ListTile(
                leading: const Icon(Icons.info_outline, color: HC.cyan),
                title: Text(t(context, 'bio')),
                subtitle: Text(bio.isEmpty ? t(context, 'bioHint') : bio, style: const TextStyle(color: HC.dim)),
                onTap: _editBio,
              ),
              ListTile(
                leading: const Icon(Icons.sticky_note_2_outlined, color: HC.cyan),
                title: Text(t(context, 'note')),
                subtitle: Text(hasNote ? _p['note'] as String : t(context, 'noteHint'), style: const TextStyle(color: HC.dim)),
                trailing: hasNote
                    ? IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => _update({'note': null, 'note_at': null}),
                      )
                    : null,
                onTap: _editNote,
              ),
              const Divider(color: HC.border),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'showTypingName')),
                subtitle: Text(t(context, 'showTypingNameDesc')),
                value: _p['show_typing_name'] == true,
                onChanged: (v) => _update({'show_typing_name': v}),
              ),
              const Divider(color: HC.border),
              ListTile(
                leading: const Icon(Icons.notifications_outlined, color: HC.cyan),
                title: Text(t(context, 'notifPreview')),
                subtitle: Text(_previewLabel(), style: const TextStyle(color: HC.dim)),
                onTap: _pickPreview,
              ),
              const Divider(color: HC.border),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'typingSound')),
                value: Fx.typeSound,
                onChanged: (v) async {
                  await Fx.setTypeSound(v);
                  if (mounted) setState(() {});
                },
              ),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'typingVibration')),
                value: Fx.typeHaptic,
                onChanged: (v) async {
                  await Fx.setTypeHaptic(v);
                  if (mounted) setState(() {});
                },
              ),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'appSounds')),
                value: Fx.sound,
                onChanged: (v) async {
                  await Fx.setSound(v);
                  if (mounted) setState(() {});
                },
              ),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'appVibration')),
                value: Fx.haptic,
                onChanged: (v) async {
                  await Fx.setHaptic(v);
                  if (mounted) setState(() {});
                },
              ),
              ListTile(
                title: Text(t(context, 'language')),
                trailing: const LangToggle(),
              ),
              const Divider(color: HC.border),
              ListTile(
                leading: const Icon(Icons.logout, color: HC.red),
                title: Text(t(context, 'logout'), style: const TextStyle(color: HC.red)),
                onTap: () async {
                  await PushService.unregister();
                  await _db.auth.signOut();
                  if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                },
              ),
              const SizedBox(height: 24),
            ]),
    );
  }
}
