import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/push_service.dart';

final _db = Supabase.instance.client;

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _showName = false;
  String _name = '';
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _db.from('profiles').select().eq('id', _db.auth.currentUser!.id).single().then((p) {
      if (!mounted) return;
      setState(() {
        _showName = p['show_typing_name'] == true;
        _name = p['display_name'];
        _loaded = true;
      });
    });
  }

  Future<void> _toggle(bool v) async {
    setState(() => _showName = v);
    await _db.from('profiles').update({'show_typing_name': v}).eq('id', _db.auth.currentUser!.id);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              ListTile(
                leading: CircleAvatar(child: Text(_name.isNotEmpty ? _name[0].toUpperCase() : '?')),
                title: Text(_name),
                subtitle: Text(_db.auth.currentUser?.email ?? ''),
              ),
              const Divider(),
              SwitchListTile(
                title: const Text('Show who I\'m typing with'),
                subtitle: const Text(
                    'On: others see "Typing with <name>" while you chat.\nOff: they only see "Typing with another".'),
                value: _showName,
                onChanged: _toggle,
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.logout),
                title: const Text('Log out'),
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
