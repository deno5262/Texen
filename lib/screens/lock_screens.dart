import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../services/chat_list_repo.dart';
import '../services/fx.dart';
import '../services/lock_service.dart';
import '../widgets/hud.dart';
import 'chat_screen.dart';

/// Number pad. [autoLen] = submit by itself when that many digits are typed.
class PinPad extends StatefulWidget {
  final String title;
  final String? subtitle;
  final int? autoLen;
  final Future<bool> Function(String pin) onSubmit;
  /// When set, a fingerprint key is shown; called after a successful fingerprint scan.
  final VoidCallback? onBio;
  const PinPad({super.key, required this.title, this.subtitle, this.autoLen, required this.onSubmit, this.onBio});

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  @override
  void initState() {
    super.initState();
    if (widget.onBio != null) WidgetsBinding.instance.addPostFrameCallback((_) => _bio());
  }

  Future<void> _bio() async {
    if (await LockService.instance.bioAuth(widget.title) && mounted) widget.onBio?.call();
  }

  String _pin = '';
  bool _wrong = false;
  bool _busy = false;

  Future<void> _submit() async {
    if (_pin.length < 4 || _busy) return;
    _busy = true;
    final ok = await widget.onSubmit(_pin);
    _busy = false;
    if (!mounted) return;
    if (!ok) {
      HapticFeedback.heavyImpact();
      setState(() {
        _wrong = true;
        _pin = '';
      });
    }
  }

  void _add(String d) {
    if (_pin.length >= 8) return;
    Fx.key();
    setState(() {
      _pin += d;
      _wrong = false;
    });
    if (widget.autoLen != null && _pin.length == widget.autoLen) _submit();
  }

  void _back() {
    if (_pin.isEmpty) return;
    Fx.back();
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  Widget _key(Widget child, VoidCallback onTap) {
    return InkResponse(
      onTap: onTap,
      radius: 40,
      child: Container(
        width: 74,
        height: 74,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: HC.panel,
          border: Border.all(color: HC.border),
        ),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dots = widget.autoLen ?? (_pin.length < 4 ? 4 : _pin.length);
    return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Icon(Icons.lock_outline, size: 46, color: HC.cyan),
      const SizedBox(height: 14),
      Text(widget.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
      if (widget.subtitle != null) ...[
        const SizedBox(height: 6),
        Text(widget.subtitle!, style: TextStyle(color: HC.dim), textAlign: TextAlign.center),
      ],
      const SizedBox(height: 22),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        for (var i = 0; i < dots; i++)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 6),
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < _pin.length ? (_wrong ? HC.red : HC.cyan) : Colors.transparent,
              border: Border.all(color: _wrong ? HC.red : HC.cyan, width: 1.5),
            ),
          ),
      ]),
      SizedBox(
        height: 28,
        child: _wrong ? Center(child: Text(t(context, 'pinWrong'), style: TextStyle(color: HC.red))) : null,
      ),
      const SizedBox(height: 8),
      for (final row in [
        ['1', '2', '3'],
        ['4', '5', '6'],
        ['7', '8', '9'],
      ])
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (final d in row)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: _key(Text(d, style: const TextStyle(fontSize: 26)), () => _add(d)),
              ),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: _key(Icon(Icons.backspace_outlined, color: HC.dim), _back),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: _key(const Text('0', style: TextStyle(fontSize: 26)), () => _add('0')),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: widget.onBio != null
                ? _key(Icon(Icons.fingerprint, color: HC.cyan, size: 32), _bio)
                : _key(Icon(Icons.check, color: HC.cyan), _submit),
          ),
        ]),
      ),
    ]);
  }
}

/// Full screen "enter PIN". Returns true when the right PIN was typed.
Future<bool> askPin(BuildContext context, {String? title}) async {
  final lock = LockService.instance;
  if (!lock.hasPin) return true;
  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (ctx) => Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
      body: SafeArea(
        child: PinPad(
          title: title ?? t(ctx, 'pinEnter'),
          autoLen: lock.pinLen,
          onBio: lock.useBio
              ? () {
                  lock.unlock();
                  Navigator.pop(ctx, true);
                }
              : null,
          onSubmit: (pin) async {
            if (lock.verify(pin)) {
              lock.unlock();
              Navigator.pop(ctx, true);
              return true;
            }
            return false;
          },
        ),
      ),
    ),
  ));
  return ok == true;
}

/// Creates (or changes) the PIN: type twice. Returns true when saved.
Future<bool> setupPin(BuildContext context) async {
  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => const _SetPinScreen(),
  ));
  return ok == true;
}

class _SetPinScreen extends StatefulWidget {
  const _SetPinScreen();
  @override
  State<_SetPinScreen> createState() => _SetPinScreenState();
}

class _SetPinScreenState extends State<_SetPinScreen> {
  String? _first;
  int _round = 0; // changes the key so the pad resets

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
      body: SafeArea(
        child: PinPad(
          key: ValueKey(_round),
          title: _first == null ? t(context, 'pinNew') : t(context, 'pinConfirm'),
          subtitle: t(context, 'pinHint'),
          onSubmit: (pin) async {
            if (_first == null) {
              setState(() {
                _first = pin;
                _round++;
              });
              return true;
            }
            if (pin == _first) {
              await LockService.instance.setPin(pin);
              if (mounted) Navigator.pop(context, true);
              return true;
            }
            setState(() {
              _first = null;
              _round++;
            });
            return true; // start over silently
          },
        ),
      ),
    );
  }
}

/// Makes sure a PIN exists (asks to create one if not). Returns true if there is one.
Future<bool> ensurePin(BuildContext context) async {
  if (LockService.instance.hasPin) return true;
  return setupPin(context);
}

// ---------------------------------------------------------------- settings
class LockSettingsScreen extends StatefulWidget {
  const LockSettingsScreen({super.key});
  @override
  State<LockSettingsScreen> createState() => _LockSettingsScreenState();
}

class _LockSettingsScreenState extends State<LockSettingsScreen> {
  final lock = LockService.instance;

  Widget _mode(String value, int? min, String label) {
    final on = lock.mode == value && (value != 'min' || lock.minutes == min);
    return ListTile(
      leading: Icon(on ? Icons.radio_button_checked : Icons.radio_button_off, color: on ? HC.cyan : HC.dim),
      title: Text(label),
      onTap: () async {
        await lock.setMode(value, min: min);
        if (mounted) setState(() {});
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(t(context, 'chatLock')), backgroundColor: Colors.transparent),
      body: ListView(children: [
        ListTile(
          leading: Icon(Icons.pin_outlined, color: HC.cyan),
          title: Text(lock.hasPin ? t(context, 'pinChange') : t(context, 'pinCreate')),
          subtitle: Text(lock.hasPin ? t(context, 'pinIsSet') : t(context, 'pinNotSet'), style: TextStyle(color: HC.dim)),
          onTap: () async {
            if (lock.hasPin && !await askPin(context)) return;
            await setupPin(context);
            if (mounted) setState(() {});
          },
        ),
        if (lock.hasPin) ...[
          SwitchListTile(
            activeColor: HC.cyan,
            secondary: Icon(Icons.fingerprint, color: HC.cyan),
            title: Text(t(context, 'useFingerprint')),
            value: lock.useBio,
            onChanged: (v) async {
              if (v && !await LockService.instance.bioAvailable()) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'noFingerprint'))));
                }
                return;
              }
              if (v && !await LockService.instance.bioAuth(t(context, 'chatLock'))) return;
              await lock.setUseBio(v);
              if (mounted) setState(() {});
            },
          ),
          Divider(color: HC.border),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(t(context, 'lockWhen'), style: TextStyle(color: HC.dim, fontWeight: FontWeight.w600)),
          ),
          _mode('every', null, t(context, 'lockEvery')),
          _mode('leave', null, t(context, 'lockLeave')),
          _mode('min', 1, t(context, 'lockAfter1')),
          _mode('min', 5, t(context, 'lockAfter5')),
          _mode('min', 15, t(context, 'lockAfter15')),
          _mode('min', 30, t(context, 'lockAfter30')),
          Divider(color: HC.border),
          SwitchListTile(
            activeColor: HC.cyan,
            title: Text(t(context, 'lockNotifText')),
            subtitle: Text(t(context, 'lockNotifTextDesc'), style: TextStyle(color: HC.dim)),
            value: lock.notifText,
            onChanged: (v) async {
              await lock.setNotifText(v);
              if (mounted) setState(() {});
            },
          ),
          Divider(color: HC.border),
          ListTile(
            leading: Icon(Icons.visibility_off_outlined, color: HC.cyan),
            title: Text(t(context, 'hiddenChats')),
            subtitle: Text(t(context, 'hiddenMenuDesc'), style: TextStyle(color: HC.dim, fontSize: 12)),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HiddenChatsScreen())),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(t(context, 'hiddenNotif'), style: TextStyle(color: HC.dim, fontWeight: FontWeight.w600)),
          ),
          SwitchListTile(
            activeColor: HC.cyan,
            title: Text(t(context, 'hiddenShowAvatar')),
            value: lock.hiddenAvatar,
            onChanged: (v) async {
              await lock.setHiddenOpts(avatar: v);
              if (mounted) setState(() {});
            },
          ),
          SwitchListTile(
            activeColor: HC.cyan,
            title: Text(t(context, 'hiddenShowName')),
            subtitle: Text(t(context, 'hiddenShowNameDesc'), style: TextStyle(color: HC.dim, fontSize: 12)),
            value: lock.hiddenName,
            onChanged: (v) async {
              await lock.setHiddenOpts(name: v);
              if (mounted) setState(() {});
            },
          ),
          for (final m in const ['full', 'dots', 'none'])
            ListTile(
              leading: Icon(lock.hiddenText == m ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: lock.hiddenText == m ? HC.cyan : HC.dim),
              title: Text(t(context, 'hiddenText_$m')),
              onTap: () async {
                await lock.setHiddenOpts(text: m);
                if (mounted) setState(() {});
              },
            ),
          Divider(color: HC.border),
          Divider(color: HC.border),
          ListTile(
            leading: Icon(Icons.lock_open, color: HC.red),
            title: Text(t(context, 'pinRemove'), style: TextStyle(color: HC.red)),
            subtitle: Text(t(context, 'pinRemoveDesc'), style: TextStyle(color: HC.dim)),
            onTap: () async {
              if (!await askPin(context)) return;
              await lock.removePin();
              if (mounted) setState(() {});
            },
          ),
        ],
      ]),
    );
  }
}

// ---------------------------------------------------------------- hidden chats
class HiddenChatsScreen extends StatefulWidget {
  const HiddenChatsScreen({super.key});
  @override
  State<HiddenChatsScreen> createState() => _HiddenChatsScreenState();
}

class _HiddenChatsScreenState extends State<HiddenChatsScreen> {
  bool _ok = false;
  List<ChatPreview> _chats = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _gate());
    LockService.instance.addListener(_relock);
  }

  @override
  void dispose() {
    LockService.instance.removeListener(_relock);
    super.dispose();
  }

  void _relock() {
    if (!mounted) return;
    if (!LockService.instance.sessionOpen && _ok) {
      setState(() => _ok = false);
      _gate();
    }
  }

  Future<void> _gate() async {
    final lock = LockService.instance;
    if (!lock.hasPin) {
      if (mounted) Navigator.pop(context);
      return;
    }
    final ok = lock.sessionOpen || await askPin(context, title: t(context, 'hiddenChats'));
    if (!mounted) return;
    if (!ok) {
      Navigator.pop(context);
      return;
    }
    setState(() => _ok = true);
    _reload();
  }

  Future<void> _reload() async {
    try {
      final all = await ChatListRepo.load();
      if (mounted) {
        setState(() {
          _chats = all.where((c) => LockService.instance.isHidden(c.info.id)).toList();
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = Supabase.instance.client.auth.currentUser?.id ?? '';
    return Scaffold(
      appBar: AppBar(title: Text(t(context, 'hiddenChats')), backgroundColor: Colors.transparent),
      body: !_ok
          ? const SizedBox()
          : _loading
              ? Center(child: CircularProgressIndicator(color: HC.cyan))
              : _chats.isEmpty
                  ? Center(child: Padding(
                      padding: const EdgeInsets.all(30),
                      child: Text(t(context, 'hiddenEmpty'), style: TextStyle(color: HC.dim), textAlign: TextAlign.center)))
                  : ListView(children: [
                      for (final c in _chats)
                        ListTile(
                          leading: Avatar(
                              url: c.info.avatar(me), name: c.info.title(me), radius: 24, group: c.info.isGroup),
                          title: Text(c.info.title(me)),
                          subtitle: Text(t(context, 'hiddenHint'), style: TextStyle(color: HC.dim, fontSize: 12)),
                          trailing: IconButton(
                            icon: Icon(Icons.visibility_outlined, color: HC.cyan),
                            tooltip: t(context, 'unhide'),
                            onPressed: () async {
                              await LockService.instance.setHidden(c.info.id, false);
                              _reload();
                            },
                          ),
                          onTap: () => Navigator.push(
                              context, MaterialPageRoute(builder: (_) => ChatScreen(info: c.info, preUnlocked: true))),
                        ),
                    ]),
    );
  }
}
