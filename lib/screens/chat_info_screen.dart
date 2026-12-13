import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models.dart';
import '../services/chat_list_repo.dart';
import '../services/presence_service.dart';
import '../services/translate_service.dart';
import '../widgets/hud.dart';
import 'profile_screens.dart';

/// Messenger-style chat details page. Pops with 'search' when the user taps Search.
class ChatInfoScreen extends StatefulWidget {
  final ConvInfo info;
  final VoidCallback onGroupTools;
  const ChatInfoScreen({super.key, required this.info, required this.onGroupTools});
  @override
  State<ChatInfoScreen> createState() => _ChatInfoScreenState();
}

class _ChatInfoScreenState extends State<ChatInfoScreen> {
  final _db = Supabase.instance.client;
  String get _me => _db.auth.currentUser!.id;
  String _trIn = '', _trOut = '';
  bool _blocked = false, _restricted = false, _muted = false;

  ConvInfo get _info => widget.info;
  String? get _otherId => _info.isGroup ? null : _info.other(_me)?['id'] as String?;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final a = await Translate.getIn(_info.id);
    final b = await Translate.getOut(_info.id);
    var blocked = false, restricted = false, muted = false;
    try {
      final o = _otherId;
      if (o != null) {
        final r = await _db.from('user_blocks').select().eq('user_id', _me).eq('target_id', o).maybeSingle();
        blocked = r != null && r['blocked'] == true;
        restricted = r != null && r['restricted'] == true;
      }
      final p = await _db
          .from('conversation_prefs')
          .select('muted_until')
          .eq('conversation_id', _info.id)
          .eq('user_id', _me)
          .maybeSingle();
      final mu = p?['muted_until'] as String?;
      muted = mu != null && DateTime.parse(mu).isAfter(DateTime.now());
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _trIn = a;
      _trOut = b;
      _blocked = blocked;
      _restricted = restricted;
      _muted = muted;
    });
  }

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  void _soon() => _snack('শিগগিরই আসছে');

  Future<String?> _pickLang(String title, String current) {
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: HC.panel,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.7,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            ),
            Expanded(
              child: ListView(children: [
                ListTile(
                  title: const Text('বন্ধ (Off)'),
                  trailing: current.isEmpty ? Icon(Icons.check, color: HC.cyan) : null,
                  onTap: () => Navigator.pop(ctx, ''),
                ),
                for (final e in Translate.langs.entries)
                  ListTile(
                    title: Text(e.value),
                    trailing: current == e.key ? Icon(Icons.check, color: HC.cyan) : null,
                    onTap: () => Navigator.pop(ctx, e.key),
                  ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _translateSheet() async {
    await showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('ট্রান্সলেট', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: Icon(Icons.translate, color: HC.cyan),
              title: const Text('আসা মেসেজ আমার ভাষায় দেখাও'),
              subtitle: Text(_trIn.isEmpty ? 'বন্ধ' : (Translate.langs[_trIn] ?? _trIn)),
              onTap: () async {
                final v = await _pickLang('আসা মেসেজ যে ভাষায় দেখবেন', _trIn);
                if (v == null) return;
                await Translate.setIn(_info.id, v);
                set(() => _trIn = v);
                if (mounted) setState(() {});
              },
            ),
            ListTile(
              leading: Icon(Icons.send_outlined, color: HC.cyan),
              title: const Text('আমার মেসেজ এই ভাষায় পাঠাও'),
              subtitle: Text(_trOut.isEmpty ? 'বন্ধ' : (Translate.langs[_trOut] ?? _trOut)),
              onTap: () async {
                final v = await _pickLang('আপনার মেসেজ যে ভাষায় যাবে', _trOut);
                if (v == null) return;
                await Translate.setOut(_info.id, v);
                set(() => _trOut = v);
                if (mounted) setState(() {});
              },
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
  }

  Future<void> _mute() async {
    try {
      if (_muted) {
        await ChatListRepo.setPref(_info.id, {'muted_until': null});
      } else {
        final d = await showModalBottomSheet<Duration>(
          context: context,
          backgroundColor: HC.panel,
          builder: (ctx) => SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(title: const Text('১ ঘণ্টা'), onTap: () => Navigator.pop(ctx, const Duration(hours: 1))),
              ListTile(title: const Text('৮ ঘণ্টা'), onTap: () => Navigator.pop(ctx, const Duration(hours: 8))),
              ListTile(title: const Text('২৪ ঘণ্টা'), onTap: () => Navigator.pop(ctx, const Duration(hours: 24))),
              ListTile(title: const Text('সবসময়'), onTap: () => Navigator.pop(ctx, const Duration(days: 36500))),
            ]),
          ),
        );
        if (d == null) return;
        await ChatListRepo.setPref(
            _info.id, {'muted_until': DateTime.now().toUtc().add(d).toIso8601String()});
      }
      await _load();
    } catch (_) {
      _snack('হয়নি');
    }
  }

  Future<void> _nickname() async {
    final o = _otherId;
    if (o == null) return;
    final c = TextEditingController(text: Nick.map[o] ?? '');
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        title: const Text('ডাকনাম'),
        content: TextField(controller: c, maxLength: 30, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('বাতিল')),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('সেভ')),
        ],
      ),
    );
    if (v == null) return;
    try {
      await Nick.set(o, v);
      if (mounted) setState(() {});
    } catch (_) {
      _snack('হয়নি');
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        title: const Text('চ্যাট মুছবেন?'),
        content: const Text('এই চ্যাট শুধু আপনার কাছ থেকে মুছে যাবে।'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('বাতিল')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text('মুছুন', style: TextStyle(color: HC.red))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ChatListRepo.deleteForMe(_info.id);
      if (mounted) Navigator.pop(context, 'deleted');
    } catch (_) {
      _snack('হয়নি');
    }
  }

  Widget _round(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(color: HC.panel2, shape: BoxShape.circle),
          child: Icon(icon, color: HC.text),
        ),
        const SizedBox(height: 6),
        Text(label, style: TextStyle(color: HC.text, fontSize: 12)),
      ]),
    );
  }

  Widget _sec(String s) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 22, 18, 6),
        child: Text(s, style: TextStyle(color: HC.dim, fontSize: 13)),
      );

  Widget _tile(IconData icon, String title, {String? sub, VoidCallback? onTap, Color? color, bool soon = false}) {
    return ListTile(
      leading: Icon(icon, color: color ?? HC.text),
      title: Text(title, style: TextStyle(color: color ?? HC.text)),
      subtitle: sub == null ? null : Text(sub, style: TextStyle(color: HC.dim, fontSize: 12)),
      trailing: soon ? Text('শিগগিরই', style: TextStyle(color: HC.dim, fontSize: 11)) : null,
      onTap: soon ? _soon : onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _info.title(_me);
    final o = _info.other(_me);
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
      body: ListView(children: [
        const SizedBox(height: 4),
        Center(
          child: Avatar(
            url: _info.avatar(_me),
            name: title,
            group: _info.isGroup,
            radius: 54,
            online: !_info.isGroup && PresenceService.instance.isOnline(o?['id'] as String? ?? ''),
          ),
        ),
        const SizedBox(height: 12),
        Center(child: Text(title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800))),
        const SizedBox(height: 18),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          if (!_info.isGroup && o != null)
            _round(Icons.person_outline, 'প্রোফাইল', () {
              Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(userId: o['id'] as String)));
            }),
          if (!_info.isGroup && o != null) _round(Icons.edit_outlined, 'ডাকনাম', _nickname),
          _round(Icons.search, 'সার্চ', () => Navigator.pop(context, 'search')),
          _round(Icons.translate, 'ট্রান্সলেট', _translateSheet),
        ]),
        _sec('চ্যাট ইনফো'),
        _tile(Icons.perm_media_outlined, 'মিডিয়া, ফাইল ও লিংক', soon: true),
        _tile(Icons.push_pin_outlined, 'পিন করা মেসেজ', soon: true),
        _sec('অ্যাকশন'),
        _tile(_muted ? Icons.notifications_active_outlined : Icons.notifications_off_outlined,
            _muted ? 'আনমিউট' : 'মিউট', onTap: _mute),
        _tile(Icons.translate, 'ট্রান্সলেট চ্যাট',
            sub: (_trIn.isEmpty && _trOut.isEmpty)
                ? 'বন্ধ'
                : 'দেখা: ${_trIn.isEmpty ? '—' : Translate.langs[_trIn]}  •  পাঠানো: ${_trOut.isEmpty ? '—' : Translate.langs[_trOut]}',
            onTap: _translateSheet),
        _tile(Icons.volume_up_outlined, 'নোটিফিকেশন ও সাউন্ড', soon: true),
        _tile(Icons.bubble_chart_outlined, 'চ্যাট হেড', soon: true),
        if (_info.isGroup) _tile(Icons.groups_outlined, 'গ্রুপ ও সদস্য', onTap: widget.onGroupTools),
        if (!_info.isGroup) _tile(Icons.group_add_outlined, 'এর সাথে গ্রুপ বানান', soon: true),
        _sec('প্রাইভেসি ও সাপোর্ট'),
        _tile(Icons.timer_outlined, 'অদৃশ্য হওয়া মেসেজ', soon: true),
        _tile(Icons.visibility_outlined, 'রিড রিসিপ্ট', soon: true),
        _tile(Icons.more_horiz, 'টাইপিং ইন্ডিকেটর', soon: true),
        _tile(Icons.shield_outlined, 'মেসেজ পারমিশন', soon: true),
        if (!_info.isGroup && o != null) ...[
          _tile(Icons.block, _blocked ? 'আনব্লক' : 'ব্লক', onTap: () async {
            await ChatListRepo.setBlock(o['id'] as String, blocked: !_blocked);
            _load();
          }),
          _tile(Icons.visibility_off_outlined, _restricted ? 'রেস্ট্রিক্ট তুলুন' : 'রেস্ট্রিক্ট', onTap: () async {
            await ChatListRepo.setBlock(o['id'] as String, restricted: !_restricted);
            _load();
          }),
        ],
        _tile(Icons.report_gmailerrorred_outlined, 'রিপোর্ট', sub: 'ফিডব্যাক দিন ও কনভার্সেশন রিপোর্ট করুন', soon: true),
        _tile(Icons.delete_outline, 'চ্যাট মুছুন', color: HC.red, onTap: _delete),
        const SizedBox(height: 30),
      ]),
    );
  }
}
