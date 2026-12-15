import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../services/fx.dart';
import '../services/ringtone_service.dart';
import '../widgets/hud.dart';

String _toneLabel(BuildContext context, String id) {
  switch (id) {
    case 'system':
      return t(context, 'sndDefault');
    case 'off':
      return t(context, 'soundOff');
    case 'custom':
      return t(context, 'sndCustom');
    default:
      return id[0].toUpperCase() + id.substring(1);
  }
}

/// Message notification tone. With [conv] it sets the tone of that one chat only.
class NotifSoundScreen extends StatefulWidget {
  final String? conv;
  const NotifSoundScreen({super.key, this.conv});
  @override
  State<NotifSoundScreen> createState() => _NotifSoundScreenState();
}

class _NotifSoundScreenState extends State<NotifSoundScreen> {
  String _cur = 'system';
  String _customName = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cur = await Fx.getTone(conv: widget.conv);
    final p = await Fx.customTonePath();
    if (!mounted) return;
    setState(() {
      _cur = cur;
      _customName = p == null ? '' : p.split('/').last;
    });
  }

  Future<void> _choose(String id) async {
    if (id == 'custom') {
      final ok = await Ringtone.pickCustom(prefKey: 'notif_tone', pathKey: 'notif_tone_path');
      if (!ok) return;
      if (widget.conv != null) await Fx.setConvTone(widget.conv!, null);
      await _load();
      Fx.playTone('custom');
      return;
    }
    setState(() => _cur = id);
    if (widget.conv != null) {
      await Fx.setConvTone(widget.conv!, id);
    } else {
      await Fx.setTone(id);
    }
    Fx.playTone(id);
  }

  @override
  Widget build(BuildContext context) {
    final perChat = widget.conv != null;
    final ids = [for (final id in Fx.tones) if (!(perChat && id == 'custom')) id];
    return Scaffold(
      appBar: AppBar(backgroundColor: HC.bg, elevation: 0, title: Text(t(context, 'notifSound'))),
      body: ListView(children: [
        for (final id in ids)
          RadioListTile<String>(
            activeColor: HC.cyan,
            value: id,
            groupValue: _cur,
            title: Text(_toneLabel(context, id)),
            subtitle: id == 'custom' && _customName.isNotEmpty ? Text(_customName, style: TextStyle(color: HC.dim, fontSize: 12)) : null,
            secondary: id == 'system' || id == 'off'
                ? null
                : Icon(id == 'custom' ? Icons.folder_open : Icons.play_arrow, color: HC.dim),
            onChanged: (v) {
              if (v != null) _choose(v);
            },
          ),
        const SizedBox(height: 24),
      ]),
    );
  }
}

/// Call ringtone: built-in sounds or a file from the phone.
class RingtoneScreen extends StatefulWidget {
  const RingtoneScreen({super.key});
  @override
  State<RingtoneScreen> createState() => _RingtoneScreenState();
}

class _RingtoneScreenState extends State<RingtoneScreen> {
  String _cur = 'ring';
  String _customName = '';
  AudioPlayer? _prev;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cur = await Ringtone.getId();
    final n = await Ringtone.customName();
    if (!mounted) return;
    setState(() {
      _cur = cur;
      _customName = n;
    });
  }

  Future<void> _preview(String id) async {
    await Ringtone.stop(_prev);
    _prev = await Ringtone.start(loop: false, volume: 0.9, forceId: id);
  }

  Future<void> _choose(String id) async {
    if (id == 'custom') {
      final ok = await Ringtone.pickCustom();
      if (!ok) return;
      await _load();
      _preview('custom');
      return;
    }
    setState(() => _cur = id);
    await Ringtone.setId(id);
    _preview(id);
  }

  @override
  void dispose() {
    Ringtone.stop(_prev);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(backgroundColor: HC.bg, elevation: 0, title: Text(t(context, 'ringtoneTitle'))),
      body: ListView(children: [
        for (final id in Ringtone.builtin.keys)
          RadioListTile<String>(
            activeColor: HC.cyan,
            value: id,
            groupValue: _cur,
            title: Text(Ringtone.label(id)),
            secondary: Icon(Icons.play_arrow, color: HC.dim),
            onChanged: (v) {
              if (v != null) _choose(v);
            },
          ),
        RadioListTile<String>(
          activeColor: HC.cyan,
          value: 'custom',
          groupValue: _cur,
          title: Text(t(context, 'sndCustom')),
          subtitle: _customName.isEmpty
              ? Text(t(context, 'sndPickHint'), style: TextStyle(color: HC.dim, fontSize: 12))
              : Text(_customName, style: TextStyle(color: HC.dim, fontSize: 12)),
          secondary: Icon(Icons.folder_open, color: HC.dim),
          onChanged: (v) => _choose('custom'),
        ),
        const SizedBox(height: 24),
      ]),
    );
  }
}

/// Used by the push isolate-free code paths that only need to know the tone.
Future<bool> hasOwnTone(String conv) async {
  final p = await SharedPreferences.getInstance();
  final c = p.getString('tone_$conv');
  return c != null && c.isNotEmpty;
}
