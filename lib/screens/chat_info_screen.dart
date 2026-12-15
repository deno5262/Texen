import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models.dart';
import '../services/chat_list_repo.dart';
import '../services/presence_service.dart';
import '../services/translate_service.dart';
import '../l10n.dart';
import '../widgets/hud.dart';
import '../widgets/translator_sheet.dart';
import '../services/bubble_service.dart';
import 'chat_media_screen.dart';
import 'new_group_screen.dart';
import 'profile_screens.dart';
import 'sound_screens.dart';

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
  TrSettings _tr = TrSettings();
  bool _blocked = false, _restricted = false, _muted = false;
  bool _rrOff = false, _tyOff = false;
  int _disSecs = 0;
  String _tone = '';

  ConvInfo get _info => widget.info;
  String? get _otherId => _info.isGroup ? null : _info.other(_me)?['id'] as String?;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final st = await Translate.load(_info.id);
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
    var rrOff = false, tyOff = false, dis = 0;
    var tone = '';
    try {
      final sp = await SharedPreferences.getInstance();
      rrOff = sp.getBool('rr_off_${_info.id}') ?? false;
      tyOff = sp.getBool('ty_off_${_info.id}') ?? false;
      tone = sp.getString('tone_${_info.id}') ?? '';
      final c = await _db.from('conversations').select('disappear_secs').eq('id', _info.id).maybeSingle();
      dis = (c?['disappear_secs'] as int?) ?? 0;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _rrOff = rrOff;
      _tyOff = tyOff;
      _disSecs = dis;
      _tone = tone;
      _tr = st;
      _blocked = blocked;
      _restricted = restricted;
      _muted = muted;
    });
  }

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  void _soon() => _snack(t(context, 'iSoon'));

  Future<void> _setLocal(String key, bool v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('${key}_${_info.id}', v);
    await _load();
  }

  Future<void> _pinned() async {
    try {
      final p = await _db.from('pinned_messages').select('message_id').eq('conversation_id', _info.id).maybeSingle();
      if (p == null) {
        _snack(t(context, 'iNoPinned'));
        return;
      }
      final m = await _db.from('messages').select('body,kind').eq('id', p['message_id'] as String).maybeSingle();
      if (!mounted) return;
      final body = m == null ? '' : (m['kind'] == 'text' ? (m['body'] as String? ?? '') : '[${m['kind']}]');
      final unpin = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: HC.panel,
          title: Text(t(ctx, 'iPinned')),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t(ctx, 'unpinMessage'), style: TextStyle(color: HC.red))),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t(ctx, 'iClose'))),
          ],
        ),
      );
      if (unpin == true) {
        await _db.from('pinned_messages').delete().eq('conversation_id', _info.id);
      }
    } catch (_) {
      _snack(t(context, 'iFailed'));
    }
  }

  Future<void> _chatHead() async {
    try {
      if (!await BubbleService.isOn()) {
        _snack(t(context, 'iHeadOff'));
        return;
      }
      await BubbleService.show(_info.title(_me), text: '', avatar: _info.avatar(_me) ?? '', conv: _info.id);
      _snack(t(context, 'iHeadOk'));
    } catch (_) {
      _snack(t(context, 'iFailed'));
    }
  }

  Future<void> _makeGroup() async {
    final id = await Navigator.push<String>(
        context, MaterialPageRoute(builder: (_) => NewGroupScreen(preselected: _otherId)));
    if (id != null && mounted) Navigator.pop(context, 'open:$id');
  }

  Future<void> _disappear() async {
    final opts = <int, String>{0: 'iDisOff', 3600: 'iHour1', 86400: 'iHour24', 604800: 'iDays7', 2592000: 'iDays30'};
    final v = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text(t(ctx, 'iDisappearSub'), style: TextStyle(color: HC.dim, fontSize: 13)),
          ),
          for (final e in opts.entries)
            ListTile(
              title: Text(t(ctx, e.value)),
              trailing: _disSecs == e.key ? Icon(Icons.check, color: HC.cyan) : null,
              onTap: () => Navigator.pop(ctx, e.key),
            ),
        ]),
      ),
    );
    if (v == null) return;
    try {
      await _db.rpc('set_disappear', params: {'cid': _info.id, 'secs': v});
      await _load();
    } catch (_) {
      _snack(t(context, 'iFailed'));
    }
  }

  Future<void> _report() async {
    final reasons = ['iRepSpam', 'iRepAbuse', 'iRepFake', 'iRepOther'];
    final r = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.all(14), child: Text(t(ctx, 'iReport'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
          for (final k in reasons) ListTile(title: Text(t(ctx, k)), onTap: () => Navigator.pop(ctx, k)),
        ]),
      ),
    );
    if (r == null) return;
    try {
      await _db.from('reports').insert({
        'conversation_id': _info.id,
        if (_otherId != null) 'target_id': _otherId,
        'reason': r,
      });
      _snack(t(context, 'iReported'));
    } catch (_) {
      _snack(t(context, 'iFailed'));
    }
  }

  String _disLabel() {
    switch (_disSecs) {
      case 0:
        return t(context, 'iDisOff');
      case 3600:
        return t(context, 'iHour1');
      case 86400:
        return t(context, 'iHour24');
      case 604800:
        return t(context, 'iDays7');
      case 2592000:
        return t(context, 'iDays30');
      default:
        return '${_disSecs}s';
    }
  }

  Future<void> _setTr(void Function(TrSettings) f) async {
    final st = _tr.copy();
    f(st);
    setState(() => _tr = st);
    await Translate.save(_info.id, st);
  }

  Future<void> _openTranslator() async {
    // first time: the language I read in has to be chosen
    if (_tr.showLang.isEmpty) {
      final v = await pickLanguage(context, t(context, 'trShowFirst'), '', allowOff: false);
      if (v == null || v.isEmpty) return;
      await _setTr((x) {
        x.showLang = v;
        x.enabled = true;
      });
    }
    if (!mounted) return;
    await showTranslatorSheet(context, _tr.copy(), (st) async {
      st.enabled = true;
      if (mounted) setState(() => _tr = st.copy());
      await Translate.save(_info.id, st);
    });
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
              ListTile(title: Text(t(ctx, 'iHour1')), onTap: () => Navigator.pop(ctx, const Duration(hours: 1))),
              ListTile(title: Text(t(ctx, 'iHour8')), onTap: () => Navigator.pop(ctx, const Duration(hours: 8))),
              ListTile(title: Text(t(ctx, 'iHour24')), onTap: () => Navigator.pop(ctx, const Duration(hours: 24))),
              ListTile(title: Text(t(ctx, 'iAlways')), onTap: () => Navigator.pop(ctx, const Duration(days: 36500))),
            ]),
          ),
        );
        if (d == null) return;
        await ChatListRepo.setPref(
            _info.id, {'muted_until': DateTime.now().toUtc().add(d).toIso8601String()});
      }
      await _load();
    } catch (_) {
      _snack(t(context, 'iFailed'));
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
        title: Text(t(ctx, 'iNickname')),
        content: TextField(controller: c, maxLength: 30, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t(ctx, 'cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(t(ctx, 'save'))),
        ],
      ),
    );
    if (v == null) return;
    try {
      await Nick.set(o, v);
      if (mounted) setState(() {});
    } catch (_) {
      _snack(t(context, 'iFailed'));
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        title: Text(t(ctx, 'deleteChat')),
        content: Text(t(ctx, 'deleteChatDesc')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t(ctx, 'cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t(ctx, 'delete'), style: TextStyle(color: HC.red))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ChatListRepo.deleteForMe(_info.id);
      if (mounted) Navigator.pop(context, 'deleted');
    } catch (_) {
      _snack(t(context, 'iFailed'));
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
      trailing: soon ? Text(t(context, 'iSoon'), style: TextStyle(color: HC.dim, fontSize: 11)) : null,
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
            _round(Icons.person_outline, t(context, 'profile'), () {
              Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(userId: o['id'] as String)));
            }),
          if (!_info.isGroup && o != null) _round(Icons.edit_outlined, t(context, 'iNickname'), _nickname),
          _round(Icons.search, t(context, 'search'), () => Navigator.pop(context, 'search')),
          _round(Icons.translate, t(context, 'trTitle'), _openTranslator),
        ]),
        _sec(t(context, 'iChatInfo')),
        _tile(Icons.perm_media_outlined, t(context, 'iMedia'),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatMediaScreen(convId: _info.id)))),
        _tile(Icons.push_pin_outlined, t(context, 'iPinned'), onTap: _pinned),
        _sec(t(context, 'iActions')),
        _tile(_muted ? Icons.notifications_active_outlined : Icons.notifications_off_outlined,
            t(context, _muted ? 'unmute' : 'mute'), onTap: _mute),
        SwitchListTile(
          activeColor: HC.cyan,
          secondary: Icon(Icons.translate, color: HC.text),
          title: Text(t(context, 'trTitle')),
          subtitle: Text(t(context, 'trToggleSub'), style: TextStyle(color: HC.dim, fontSize: 12)),
          value: _tr.enabled,
          onChanged: (v) async {
            if (v && _tr.showLang.isEmpty) {
              await _openTranslator();
            } else {
              await _setTr((x) => x.enabled = v);
            }
          },
        ),
        _tile(Icons.volume_up_outlined, t(context, 'iNotif'),
            sub: _tone.isEmpty ? t(context, 'sndDefault') : _tone[0].toUpperCase() + _tone.substring(1),
            onTap: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => NotifSoundScreen(conv: _info.id)));
              _load();
            }),
        _tile(Icons.bubble_chart_outlined, t(context, 'iHead'), onTap: _chatHead),
        if (_info.isGroup) _tile(Icons.groups_outlined, t(context, 'iGroupTools'), onTap: widget.onGroupTools),
        if (!_info.isGroup) _tile(Icons.group_add_outlined, t(context, 'iMakeGroup'), onTap: _makeGroup),
        _sec(t(context, 'iPrivacy')),
        _tile(Icons.timer_outlined, t(context, 'iDisappear'), sub: _disLabel(), onTap: _disappear),
        SwitchListTile(
          activeColor: HC.cyan,
          secondary: Icon(Icons.visibility_outlined, color: HC.text),
          title: Text(t(context, 'iRead')),
          subtitle: Text(t(context, 'iReadSub'), style: TextStyle(color: HC.dim, fontSize: 12)),
          value: !_rrOff,
          onChanged: (v) => _setLocal('rr_off', !v),
        ),
        SwitchListTile(
          activeColor: HC.cyan,
          secondary: Icon(Icons.more_horiz, color: HC.text),
          title: Text(t(context, 'iTyping')),
          subtitle: Text(t(context, 'iTypingSub'), style: TextStyle(color: HC.dim, fontSize: 12)),
          value: !_tyOff,
          onChanged: (v) => _setLocal('ty_off', !v),
        ),
        _tile(Icons.shield_outlined, t(context, 'iPerm'), soon: true),
        if (!_info.isGroup && o != null) ...[
          _tile(Icons.block, t(context, _blocked ? 'unblock' : 'block'), onTap: () async {
            await ChatListRepo.setBlock(o['id'] as String, blocked: !_blocked);
            _load();
          }),
          _tile(Icons.visibility_off_outlined, t(context, _restricted ? 'unrestrict' : 'restrict'), onTap: () async {
            await ChatListRepo.setBlock(o['id'] as String, restricted: !_restricted);
            _load();
          }),
        ],
        _tile(Icons.report_gmailerrorred_outlined, t(context, 'iReport'), sub: t(context, 'iReportSub'), onTap: _report),
        _tile(Icons.delete_outline, t(context, 'iDeleteChat'), color: HC.red, onTap: _delete),
        const SizedBox(height: 30),
      ]),
    );
  }
}
