import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../services/fx.dart';
import '../services/media_service.dart';
import '../services/push_service.dart';
import '../widgets/hud.dart';

final _db = Supabase.instance.client;

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _showName = false;
  String _name = '';
  String? _avatar;
  bool _loaded = false;
  String get _me => _db.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    _db.from('profiles').select().eq('id', _me).single().then((p) {
      if (!mounted) return;
      setState(() {
        _showName = p['show_typing_name'] == true;
        _name = p['display_name'] as String;
        _avatar = p['avatar_url'] as String?;
        _loaded = true;
      });
    });
  }

  Future<void> _toggle(bool v) async {
    setState(() => _showName = v);
    await _db.from('profiles').update({'show_typing_name': v}).eq('id', _me);
  }

  Future<void> _changePhoto() async {
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 512, imageQuality: 80);
      if (x == null) return;
      final bytes = await x.readAsBytes();
      final path = '$_me/avatar.jpg';
      await Media.upload('avatars', path, bytes, 'image/jpeg', upsert: true);
      final url = '${_db.storage.from('avatars').getPublicUrl(path)}?v=${DateTime.now().millisecondsSinceEpoch}';
      await _db.from('profiles').update({'avatar_url': url}).eq('id', _me);
      if (mounted) setState(() => _avatar = url);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'failed'))));
    }
  }

  Future<void> _editName() async {
    final c = TextEditingController(text: _name);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        title: Text(t(context, 'editName')),
        content: HudField(controller: c, hint: t(context, 'yourName'), autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t(context, 'cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t(context, 'save'))),
        ],
      ),
    );
    final v = c.text.trim();
    if (ok == true && v.isNotEmpty) {
      await _db.from('profiles').update({'display_name': v}).eq('id', _me);
      if (mounted) setState(() => _name = v);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(t(context, 'settings')),
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              const SizedBox(height: 8),
              Center(
                child: GestureDetector(
                  onTap: _changePhoto,
                  child: Stack(children: [
                    Avatar(url: _avatar, name: _name, radius: 48),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: CircleAvatar(
                          radius: 15,
                          backgroundColor: HC.cyan,
                          child: const Icon(Icons.camera_alt, size: 16, color: HC.onCyan)),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: 10),
              ListTile(
                title: Center(child: Text(_name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
                subtitle: Center(child: Text(_db.auth.currentUser?.email ?? '', style: const TextStyle(color: HC.dim))),
                onTap: _editName,
              ),
              const Divider(color: HC.border),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'showTypingName')),
                subtitle: Text(t(context, 'showTypingNameDesc')),
                value: _showName,
                onChanged: _toggle,
              ),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'typingSound')),
                value: Fx.sound,
                onChanged: (v) async {
                  await Fx.setSound(v);
                  if (mounted) setState(() {});
                },
              ),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'vibration')),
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
            ]),
    );
  }
}
