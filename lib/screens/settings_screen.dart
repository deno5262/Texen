import 'package:flutter/material.dart';
import 'templates_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../services/bubble_service.dart';
import '../services/fx.dart';
import '../services/local_cache.dart';
import '../services/push_service.dart';
import '../widgets/hud.dart';
import 'lock_screens.dart';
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
  bool _bubbles = false;
  String? _bubbleErr;
  String? _bubbleDbg;
  String get _me => _db.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    _reload();
    _refreshBubbleInfo();
    BubbleService.isOn().then((v) {
      if (mounted) setState(() => _bubbles = v);
    });
  }

  Future<void> _reload() async {
    try {
      final p = await _db.from('profiles').select().eq('id', _me).single();
      if (mounted) setState(() { _p = Map<String, dynamic>.from(p); _loaded = true; });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _update(Map<String, dynamic> fields) async {
    try {
      await _db.from('profiles').update(fields).eq('id', _me);
      await _reload();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'failed'))));
    }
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

  Future<void> _notifCheck() async {
    Future<void> show() async {
      await PushService.registerForUser();
      final lines = await PushService.diagnose();
      if (!mounted) return;
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: HC.panel,
          title: Text(t(context, 'notifCheck')),
          content: SingleChildScrollView(child: Text(lines.join('\n'), style: const TextStyle(height: 1.5))),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, 'test'), child: Text(t(context, 'notifTest'))),
            TextButton(onPressed: () => Navigator.pop(ctx, 'retry'), child: Text(t(context, 'retry'))),
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t(context, 'cancel'))),
          ],
        ),
      );
      if (action == 'test') {
        await PushService.test();
      } else if (action == 'retry') {
        await show();
      }
    }

    await show();
  }

  void _refreshBubbleInfo() {
    BubbleService.lastErr().then((e) {
      if (mounted) setState(() => _bubbleErr = e);
    });
    BubbleService.lastDbg().then((e) {
      if (mounted) setState(() => _bubbleDbg = e);
    });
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
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'showTypingName')),
                subtitle: Text(t(context, 'showTypingNameDesc')),
                value: _p['show_typing_name'] == true,
                onChanged: (v) => _update({'show_typing_name': v}),
              ),
              Divider(color: HC.border),
              SwitchListTile(
                activeColor: HC.cyan,
                title: Text(t(context, 'bubbles')),
                subtitle: Text(t(context, 'bubblesDesc')),
                value: _bubbles,
                onChanged: (v) async {
                  final ok = await BubbleService.setOn(v);
                  if (!mounted) return;
                  setState(() => _bubbles = v && ok);
                  if (v && !ok) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(t(context, 'bubblesPerm'))));
                  }
                },
              ),
              ListTile(
                leading: Icon(Icons.bubble_chart_outlined, color: HC.cyan),
                title: Text(t(context, 'testBubble')),
                subtitle: _bubbleDbg == null ? null : Text(_bubbleDbg!, style: TextStyle(color: HC.dim, fontSize: 11)),
                onTap: () async {
                  await BubbleService.show('TextGen', text: 'Test message', conv: '');
                  await Future.delayed(const Duration(seconds: 2));
                  _refreshBubbleInfo();
                },
              ),
              if (_bubbleErr != null)
                ListTile(
                  dense: true,
                  leading: Icon(Icons.bug_report_outlined, color: HC.red),
                  title: Text(t(context, 'bubbleErr')),
                  subtitle: Text(_bubbleErr!, style: TextStyle(color: HC.dim, fontSize: 11)),
                ),
              Divider(color: HC.border),
              ListTile(
                leading: Icon(Icons.music_note_outlined, color: HC.cyan),
                title: Text(t(context, 'notifSound')),
                subtitle: Text(t(context, 'notifSoundDesc'), style: TextStyle(color: HC.dim)),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const _SoundPicker())),
              ),
              ListTile(
                leading: Icon(Icons.notifications_outlined, color: HC.cyan),
                title: Text(t(context, 'notifPreview')),
                subtitle: Text(_previewLabel(), style: TextStyle(color: HC.dim)),
                onTap: _pickPreview,
              ),
              ListTile(
                leading: Icon(Icons.notification_important_outlined, color: HC.cyan),
                title: Text(t(context, 'notifCheck')),
                onTap: _notifCheck,
              ),
              Divider(color: HC.border),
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
              ListTile(
                leading: Icon(Icons.auto_awesome, color: HC.cyan),
                title: Text(t(context, 'tplTitle')),
                subtitle: Text(t(context, 'tplSub'), style: TextStyle(color: HC.dim, fontSize: 12)),
                trailing: Icon(Icons.chevron_right, color: HC.dim),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TemplatesScreen())),
              ),
              ListTile(
                leading: Icon(Icons.lock_outline, color: HC.cyan),
                title: Text(t(context, 'chatLock')),
                trailing: Icon(Icons.chevron_right, color: HC.dim),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const LockSettingsScreen())),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text(t(context, 'theme'), style: TextStyle(color: HC.dim, fontWeight: FontWeight.w600)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(children: [
                  for (final p in [HudPalette.cyan, HudPalette.love_])
                    Expanded(
                      child: GestureDetector(
                        onTap: () => HC.setTheme(p.id),
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          height: 92,
                          alignment: Alignment.bottomCenter,
                          padding: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            gradient: LinearGradient(
                                begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [p.bgTop, p.bg]),
                            border: Border.all(color: HC.p.id == p.id ? p.accent : p.border, width: HC.p.id == p.id ? 2.5 : 1),
                          ),
                          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Icon(p.id == 'love' ? Icons.favorite : Icons.grid_4x4, color: p.accent, size: 18),
                            const SizedBox(width: 6),
                            Text(t(context, p.id == 'love' ? 'themeLove' : 'themeCyan'),
                                style: TextStyle(color: p.text, fontSize: 13, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      ),
                    ),
                ]),
              ),
              Divider(color: HC.border),
              ListTile(
                leading: Icon(Icons.logout, color: HC.red),
                title: Text(t(context, 'logout'), style: TextStyle(color: HC.red)),
                onTap: () async {
                  await PushService.unregister();
                  await LocalCache.clearAll();
                  await _db.auth.signOut();
                  if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                },
              ),
              const SizedBox(height: 24),
            ]),
    );
  }
}


class _SoundPicker extends StatefulWidget {
  const _SoundPicker();
  @override
  State<_SoundPicker> createState() => _SoundPickerState();
}

class _SoundPickerState extends State<_SoundPicker> {
  String _cur = 'system';

  @override
  void initState() {
    super.initState();
    Fx.getTone().then((v) {
      if (mounted) setState(() => _cur = v);
    });
  }

  String _label(String id) {
    switch (id) {
      case 'system':
        return 'Default (system)';
      case 'off':
        return t(context, 'soundOff');
      default:
        return id[0].toUpperCase() + id.substring(1);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(backgroundColor: HC.bg, elevation: 0, title: Text(t(context, 'notifSound'))),
      body: ListView(children: [
        for (final id in Fx.tones)
          RadioListTile<String>(
            activeColor: HC.cyan,
            value: id,
            groupValue: _cur,
            title: Text(_label(id)),
            secondary: id == 'system' || id == 'off' ? null : Icon(Icons.play_arrow, color: HC.dim),
            onChanged: (v) async {
              if (v == null) return;
              setState(() => _cur = v);
              await Fx.setTone(v);
              Fx.playTone(v);
            },
          ),
      ]),
    );
  }
}
