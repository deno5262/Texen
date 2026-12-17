import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import '../services/ringtone_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:record/record.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../call_log.dart';
import '../config.dart';
import '../l10n.dart';
import '../services/call_service.dart';
import '../services/push_service.dart';
import '../widgets/hud.dart';

final _db = Supabase.instance.client;

class CallScreen extends StatefulWidget {
  final String callId, peerId, peerName;
  final String? peerAvatar, convId;
  final bool video, isCaller, autoAccept;
  const CallScreen({
    super.key,
    required this.callId,
    required this.peerId,
    required this.peerName,
    this.peerAvatar,
    this.convId,
    required this.video,
    required this.isCaller,
    this.autoAccept = false,
  });

  @override
  State<CallScreen> createState() => _CallScreenState();
}

enum _Phase { ringing, connecting, connected, ended }

class _CallScreenState extends State<CallScreen> {
  _Phase _phase = _Phase.ringing;
  String _note = '';
  RealtimeChannel? _room;
  RealtimeChannel? _ackCh;
  bool _peerRinging = false; // caller side: the other phone confirmed it is ringing
  RTCPeerConnection? _pc;
  MediaStream? _local;
  final _localR = RTCVideoRenderer();
  final _remoteR = RTCVideoRenderer();
  final List<RTCIceCandidate> _pendingIce = [];
  bool _remoteSet = false;
  bool _muted = false;
  bool _speaker = false;
  bool _camOff = false;
  bool _ending = false;
  bool _everConnected = false;
  String _dbg = '';
  bool _sharing = false; // I am sharing my screen
  bool _remoteVideo = false; // the other side sends video (camera or screen)
  MediaStream? _screen;
  Timer? _timeout, _tick, _vib;
  AudioPlayer? _ring;
  int _seconds = 0;
  String get _me => _db.auth.currentUser!.id;
  late bool _video = widget.video;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await _localR.initialize();
    await _remoteR.initialize();
    _speaker = widget.video;
    _joinRoom();
    _startRing();
    _timeout = Timer(const Duration(seconds: 45), () => _finish(t(context, 'noAnswer'), signal: true));
    if (widget.isCaller) {
      try {
        await _prepareMedia();
        await _sendInvite();
      } catch (e) {
        _finish('${t(context, 'callFailed')}: $e', signal: false);
      }
    }
    if (!widget.isCaller && widget.autoAccept) {
      await Future.delayed(const Duration(milliseconds: 400));
      if (mounted && _phase == _Phase.ringing) _accept();
    }
    if (mounted) setState(() {});
  }

  // ---------------- signalling ----------------
  void _joinRoom() {
    if (widget.isCaller) {
      // "Calling…" until the other phone says it is ringing (it can be asleep or have the app closed; only data must be on)
      _ackCh = _db.channel('callack:${widget.callId}')
        ..onBroadcast(event: 'ringing', callback: (_) {
          if (_phase != _Phase.ringing || _peerRinging) return;
          _peerRinging = true;
          _stopRing();
          _startRing();
          if (mounted) setState(() {});
        })
        ..subscribe();
    }
    final ch = _db.channel('callroom:${widget.callId}');
    _room = ch;
    ch
        .onBroadcast(event: 'accepted', callback: (p) {
          if (p['from'] != _me && widget.isCaller) _makeOffer();
        })
        .onBroadcast(event: 'offer', callback: (p) => _onOffer(Map<String, dynamic>.from(p)))
        .onBroadcast(event: 'answer', callback: (p) => _onAnswer(Map<String, dynamic>.from(p)))
        .onBroadcast(event: 'ice', callback: (p) => _onIce(Map<String, dynamic>.from(p)))
        .onBroadcast(event: 'busy', callback: (p) {
          if (p['from'] != _me && widget.isCaller) _onBusy((p['mins'] as num?)?.toInt() ?? 0);
        })
        .onBroadcast(event: 'end', callback: (p) {
          if (p['from'] != _me) _finish(t(context, 'callEnded'), signal: false);
        })
        .subscribe();
  }

  void _send(String event, Map<String, dynamic> payload) {
    _room?.sendBroadcastMessage(event: event, payload: {...payload, 'from': _me});
  }

  Future<void> _sendInvite() async {
    final me = await _db.from('profiles').select('display_name,avatar_url').eq('id', _me).single();
    final payload = {
      'call_id': widget.callId,
      'from_id': _me,
      'name': me['display_name'] ?? '',
      'avatar': me['avatar_url'] ?? '',
      'video': widget.video,
      'conv_id': widget.convId ?? '',
    };
    // 1) straight to the other person's open app
    final inbox = _db.channel('inbox:${widget.peerId}');
    inbox.subscribe((status, _) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        inbox.sendBroadcastMessage(event: 'invite', payload: payload);
        Future.delayed(const Duration(seconds: 2), () => _db.removeChannel(inbox));
      }
    });
    // 2) push, so a closed / sleeping phone rings too
    try {
      await _db.functions.invoke('send-call', body: {
        'to': widget.peerId,
        'call_id': widget.callId,
        'video': widget.video,
        'conv_id': widget.convId ?? '',
      });
    } catch (_) {}
  }

  // ---------------- media + peer connection ----------------
  Future<void> _prepareMedia() async {
    _local = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': widget.video ? {'facingMode': 'user'} : false,
    });
    _localR.srcObject = _local;
  }

  Future<void> _createPc() async {
    _pc = await createPeerConnection({
      'sdpSemantics': 'unified-plan',
      'iceServers': AppConfig.iceServers,
    });
    for (final t in _local!.getTracks()) {
      await _pc!.addTrack(t, _local!);
    }
    _pc!.onIceCandidate = (c) {
      if (c.candidate != null) _send('ice', {'c': c.toMap()});
    };
    _pc!.onTrack = (e) {
      if (e.streams.isNotEmpty) {
        _remoteR.srcObject = e.streams[0];
      }
      if (e.track.kind == 'video') {
        _remoteVideo = true;
        e.track.onMute = () {
          if (mounted) setState(() => _remoteVideo = false);
        };
        e.track.onUnMute = () {
          if (mounted) setState(() => _remoteVideo = true);
        };
        e.track.onEnded = () {
          if (mounted) setState(() => _remoteVideo = false);
        };
      }
      if (mounted) setState(() {});
    };
    _pc!.onIceConnectionState = (s) {
      if (mounted) setState(() => _dbg = 'ICE: ${s.name.replaceFirst('RTCIceConnectionState', '')}');
    };
    _pc!.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) _onConnected();
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _finish('${t(context, 'callFailed')} ($_dbg)', signal: true);
      }
    };
    await Helper.setSpeakerphoneOn(_speaker);
  }

  Future<void> _makeOffer() async {
    if (_pc != null || _ending) return;
    _setPhase(_Phase.connecting);
    try {
      if (_local == null) await _prepareMedia();
      await _createPc();
      final offer = await _pc!.createOffer({});
      await _pc!.setLocalDescription(offer);
      _send('offer', {'sdp': offer.sdp, 'type': offer.type});
    } catch (e) {
      _finish('${t(context, 'callFailed')}: $e', signal: true);
    }
  }

  /// Sends a fresh offer on the open connection (used when a screen-share track is added or removed).
  Future<void> _renegotiate() async {
    final pc = _pc;
    if (pc == null) return;
    final offer = await pc.createOffer({});
    await pc.setLocalDescription(offer);
    _send('offer', {'sdp': offer.sdp, 'type': offer.type});
  }

  Future<RTCRtpSender?> _videoSender() async {
    final pc = _pc;
    if (pc == null) return null;
    for (final snd in await pc.getSenders()) {
      if (snd.track?.kind == 'video') return snd;
    }
    return null;
  }

  Future<void> _toggleShare() async {
    if (_pc == null || _phase != _Phase.connected) return;
    if (_sharing) {
      await _stopShare();
      return;
    }
    try {
      final s = await navigator.mediaDevices.getDisplayMedia({'video': true, 'audio': false});
      final tracks = s.getVideoTracks();
      if (tracks.isEmpty) return;
      final track = tracks.first;
      track.onEnded = () => _stopShare();
      _screen = s;
      final vs = await _videoSender();
      if (vs != null) {
        await vs.replaceTrack(track); // video call: the screen replaces the camera
      } else {
        await _pc!.addTrack(track, s); // voice call: a video track is added
        await _renegotiate();
      }
      if (mounted) setState(() => _sharing = true);
    } catch (_) {
      _screen = null;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'shareFailed'))));
    }
  }

  Future<void> _stopShare() async {
    if (!_sharing && _screen == null) return;
    final scr = _screen;
    _screen = null;
    if (mounted) setState(() => _sharing = false);
    try {
      final vs = await _videoSender();
      final cams = _local?.getVideoTracks() ?? <MediaStreamTrack>[];
      if (vs != null) {
        if (cams.isNotEmpty) {
          await vs.replaceTrack(cams.first); // back to the camera
        } else {
          await _pc?.removeTrack(vs);
          await _renegotiate();
        }
      }
    } catch (_) {}
    try {
      for (final tr in scr?.getTracks() ?? <MediaStreamTrack>[]) {
        await tr.stop();
      }
      await scr?.dispose();
    } catch (_) {}
  }

  Future<void> _onOffer(Map<String, dynamic> p) async {
    if (p['from'] == _me) return;
    if (widget.isCaller && _pc == null) return;
    try {
      if (_pc == null) await _createPc();
      await _pc!.setRemoteDescription(RTCSessionDescription(p['sdp'] as String?, p['type'] as String?));
      _remoteSet = true;
      await _flushIce();
      final ans = await _pc!.createAnswer({});
      await _pc!.setLocalDescription(ans);
      _send('answer', {'sdp': ans.sdp, 'type': ans.type});
    } catch (e) {
      _finish('${t(context, 'callFailed')}: $e', signal: true);
    }
  }

  Future<void> _onAnswer(Map<String, dynamic> p) async {
    if (p['from'] == _me || _pc == null) return;
    try {
      await _pc!.setRemoteDescription(RTCSessionDescription(p['sdp'] as String?, p['type'] as String?));
      _remoteSet = true;
      await _flushIce();
    } catch (_) {}
  }

  Future<void> _onIce(Map<String, dynamic> p) async {
    if (p['from'] == _me) return;
    final c = Map<String, dynamic>.from(p['c'] as Map);
    final cand = RTCIceCandidate(c['candidate'] as String?, c['sdpMid'] as String?, (c['sdpMLineIndex'] as num?)?.toInt());
    if (_pc == null || !_remoteSet) {
      _pendingIce.add(cand);
    } else {
      try {
        await _pc!.addCandidate(cand);
      } catch (_) {}
    }
  }

  Future<void> _flushIce() async {
    for (final c in _pendingIce) {
      try {
        await _pc!.addCandidate(c);
      } catch (_) {}
    }
    _pendingIce.clear();
  }

  // ---------------- state ----------------
  void _setPhase(_Phase p) {
    if (!mounted) return;
    setState(() => _phase = p);
  }

  void _onConnected() {
    if (_phase == _Phase.connected || _ending) return;
    _timeout?.cancel();
    _stopRing();
    _everConnected = true;
    _setPhase(_Phase.connected);
    HapticFeedback.mediumImpact();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _seconds++);
    });
  }

  Future<void> _accept() async {
    _stopRing();
    PushService.cancelCall(widget.callId);
    _setPhase(_Phase.connecting);
    try {
      await _prepareMedia();
      // wait a moment for the room subscription, then tell the caller we are in
      await Future.delayed(const Duration(milliseconds: 600));
      _send('accepted', {});
    } catch (e) {
      _finish('${t(context, 'callFailed')}: $e', signal: true);
    }
  }

  /// Tells a closed phone to stop ringing (its notification is removed by a push).
  Future<void> _cancelPush() async {
    try {
      await _db.functions.invoke('send-call', body: {'to': widget.peerId, 'call_id': widget.callId, 'cancel': true});
    } catch (_) {}
  }

  // ---------------- "I am busy" ----------------
  void _busyMenu() {
    final ctl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: HC.panel,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t(ctx, 'busyTitle'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(t(ctx, 'busySub'), style: TextStyle(color: HC.dim, fontSize: 12)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final m in const [0, 5, 10, 15, 30, 60])
              ActionChip(
                label: Text(m == 0 ? t(ctx, 'busyNowBtn') : '$m ${t(ctx, 'busyMin')}'),
                onPressed: () {
                  Navigator.pop(ctx);
                  _sendBusy(m);
                },
              ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(
                controller: ctl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(hintText: t(ctx, 'busyCustom'), filled: true, fillColor: HC.panel2, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none)),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: HC.cyan, foregroundColor: HC.onCyan),
              onPressed: () {
                final m = int.tryParse(ctl.text.trim());
                if (m == null || m <= 0 || m > 1440) return;
                Navigator.pop(ctx);
                _sendBusy(m);
              },
              child: Text(t(ctx, 'send')),
            ),
          ]),
        ]),
      ),
    );
  }

  Future<void> _sendBusy(int mins) async {
    if (_ending) return;
    _send('busy', {'mins': mins});
    final bn = langNotifier.value == 'bn';
    final body = bn
        ? (mins > 0 ? '📵 আমি এখন ব্যস্ত, প্রায় $mins মিনিট পরে কল করুন' : '📵 আমি এখন ব্যস্ত')
        : (mins > 0 ? "📵 I'm busy right now, please call again in about $mins min" : "📵 I'm busy right now");
    try {
      var conv = widget.convId ?? '';
      if (conv.isEmpty) conv = await _db.rpc('get_or_create_dm', params: {'other': widget.peerId}) as String;
      await _db.from('messages').insert({'conversation_id': conv, 'sender_id': _me, 'kind': 'text', 'body': body});
    } catch (_) {}
    await Future.delayed(const Duration(milliseconds: 500));
    _finish(t(context, 'callEnded'), signal: false);
  }

  Future<void> _onBusy(int mins) async {
    if (_ending) return;
    final bn = langNotifier.value == 'bn';
    final shown = mins > 0 ? t(context, 'busyIn').replaceAll('%m', '$mins') : t(context, 'busyNowMsg');
    final en = mins > 0 ? 'He is busy right now. Please call again in about $mins minutes.' : 'He is busy right now. Please try again later.';
    _finish(shown, signal: false);
    try {
      final tts = FlutterTts();
      var lang = bn ? 'bn-BD' : 'en-US';
      var say = shown;
      if (bn && await tts.isLanguageAvailable(lang) != true) {
        lang = 'en-US';
        say = en;
      }
      await tts.setLanguage(lang);
      await tts.speak(say);
    } catch (_) {}
  }

  void _decline() => _finish(t(context, 'callEnded'), signal: true);

  Future<void> _finish(String note, {required bool signal}) async {
    if (_ending) return;
    _ending = true;
    _timeout?.cancel();
    _tick?.cancel();
    _stopRing();
    PushService.cancelCall(widget.callId);
    if (signal) {
      _send('end', {});
      CallService.sendEnd(widget.callId, _me);
      if (widget.isCaller) _cancelPush();
    }
    _writeLog();
    if (mounted) setState(() {
      _phase = _Phase.ended;
      _note = note;
    });
    await Future.delayed(const Duration(milliseconds: 900));
    await _cleanup();
    CallService.instance.inCall = false;
    if (mounted) Navigator.of(context).maybePop();
  }

  bool _logged = false;

  /// The caller leaves a line in the chat: missed / call ended + duration.
  Future<void> _writeLog() async {
    if (_logged || !widget.isCaller || widget.convId == null || widget.convId!.isEmpty) return;
    _logged = true;
    try {
      await _db.from('messages').insert({
        'conversation_id': widget.convId,
        'sender_id': _me,
        'kind': 'text',
        'body': CallLog.build(widget.video, _everConnected, _seconds),
      });
    } catch (_) {}
  }

  Future<void> _cleanup() async {
    try {
      for (final t in _local?.getTracks() ?? <MediaStreamTrack>[]) {
        await t.stop();
      }
      await _local?.dispose();
    } catch (_) {}
    try {
      for (final tr in _screen?.getTracks() ?? <MediaStreamTrack>[]) {
        await tr.stop();
      }
      await _screen?.dispose();
    } catch (_) {}
    try {
      await _pc?.close();
    } catch (_) {}
    final r = _room;
    _room = null;
    if (r != null) _db.removeChannel(r);
    final a = _ackCh;
    _ackCh = null;
    if (a != null) _db.removeChannel(a);
  }

  // ---------------- ring ----------------
  Future<void> _startRing() async {
    // incoming: the chosen ringtone, loud, looping. outgoing: the same tone, quieter (ringback)
    if (widget.isCaller) {
      _ring = await Ringtone.startBack(_peerRinging ? 'ringing' : 'calling');
    } else {
      PushService.cancelCall(widget.callId); // the screen is up: stop the notification's own sound
      _ring = await Ringtone.start(loop: true, volume: 1.0);
    }
    if (!widget.isCaller) {
      _vib = Timer.periodic(const Duration(milliseconds: 1500), (_) => HapticFeedback.heavyImpact());
    }
  }

  void _stopRing() {
    _vib?.cancel();
    final p = _ring;
    _ring = null;
    Ringtone.stop(p);
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _tick?.cancel();
    _stopRing();
    if (!_ending) {
      _ending = true;
      _send('end', {});
      CallService.sendEnd(widget.callId, _me);
      if (widget.isCaller) _cancelPush();
      _writeLog();
      PushService.cancelCall(widget.callId);
      _cleanup();
      CallService.instance.inCall = false;
    }
    _localR.dispose();
    _remoteR.dispose();
    super.dispose();
  }

  // ---------------- UI ----------------
  String get _status {
    switch (_phase) {
      case _Phase.ringing:
        return widget.isCaller
            ? (_peerRinging ? t(context, 'ringing') : t(context, 'calling'))
            : (widget.video ? t(context, 'incomingVideo') : t(context, 'incomingVoice'));
      case _Phase.connecting:
        return t(context, 'connecting');
      case _Phase.connected:
        final m = (_seconds ~/ 60).toString().padLeft(2, '0');
        final s = (_seconds % 60).toString().padLeft(2, '0');
        return '$m:$s';
      case _Phase.ended:
        return _note;
    }
  }

  Widget _round(IconData icon, VoidCallback onTap, {Color? bg, bool active = false, double size = 56}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: bg ?? (active ? HC.cyan : const Color(0x33FFFFFF)),
        ),
        child: Icon(icon, color: (bg == null && active) ? Colors.black : Colors.white, size: size * 0.45),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showVideo = (_video || _remoteVideo) && _phase == _Phase.connected && _remoteR.srcObject != null;
    final incomingRinging = !widget.isCaller && _phase == _Phase.ringing;
    final fit = (_remoteVideo && !_video) ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover;
    return PopScope(
      canPop: _phase == _Phase.ended,
      child: Scaffold(
        backgroundColor: const Color(0xFF050A14),
        body: Stack(children: [
          if (showVideo) Positioned.fill(child: RTCVideoView(_remoteR, objectFit: fit)),
          if (!showVideo)
            Positioned.fill(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Avatar(url: widget.peerAvatar, name: widget.peerName, radius: 64),
                const SizedBox(height: 22),
                Text(widget.peerName, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Text(_status, style: TextStyle(color: HC.cyan, fontSize: 16)),
                if (_dbg.isNotEmpty) Text(_dbg, style: TextStyle(color: HC.dim, fontSize: 11)),
              ]),
            ),
          if (showVideo)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(children: [
                    Text(widget.peerName, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, shadows: [Shadow(blurRadius: 6)])),
                    Text(_status, style: TextStyle(color: HC.cyan, shadows: [Shadow(blurRadius: 6)])),
                  ]),
                ),
              ),
            ),
          if (_video && _local != null && _phase != _Phase.ringing && !_camOff && _phase != _Phase.ended)
            Positioned(
              right: 14,
              top: 90,
              width: 100,
              height: 140,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: RTCVideoView(_localR, mirror: true, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
              ),
            ),
          if (_sharing)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: SafeArea(
                child: GestureDetector(
                  onTap: _toggleShare,
                  child: Container(
                    margin: const EdgeInsets.all(10),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(color: HC.red, borderRadius: BorderRadius.circular(20)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.screen_share, size: 18, color: Colors.white),
                      const SizedBox(width: 8),
                      Flexible(child: Text(t(context, 'sharingNow'), style: const TextStyle(color: Colors.white))),
                    ]),
                  ),
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 28),
                child: incomingRinging
                    ? Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                        Column(mainAxisSize: MainAxisSize.min, children: [
                          _round(Icons.call_end, _decline, bg: const Color(0xFFE53935), size: 70),
                          const SizedBox(height: 6),
                          Text(t(context, 'decline'), style: TextStyle(color: HC.dim)),
                        ]),
                        Column(mainAxisSize: MainAxisSize.min, children: [
                          _round(Icons.schedule_send, _busyMenu, bg: const Color(0xFFEF8F00), size: 70),
                          const SizedBox(height: 6),
                          Text(t(context, 'busyBtn'), style: TextStyle(color: HC.dim)),
                        ]),
                        Column(mainAxisSize: MainAxisSize.min, children: [
                          _round(widget.video ? Icons.videocam : Icons.call, _accept, bg: const Color(0xFF2E7D32), size: 70),
                          const SizedBox(height: 6),
                          Text(t(context, 'accept'), style: TextStyle(color: HC.dim)),
                        ]),
                      ])
                    : Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 14, runSpacing: 14, children: [
                        _round(_muted ? Icons.mic_off : Icons.mic, () {
                          setState(() => _muted = !_muted);
                          for (final tr in _local?.getAudioTracks() ?? <MediaStreamTrack>[]) {
                            tr.enabled = !_muted;
                          }
                        }, active: _muted),
                        _round(_speaker ? Icons.volume_up : Icons.volume_down, () {
                          setState(() => _speaker = !_speaker);
                          Helper.setSpeakerphoneOn(_speaker);
                        }, active: _speaker),
                        if (_video) ...[
                          _round(_camOff ? Icons.videocam_off : Icons.videocam, () {
                            setState(() => _camOff = !_camOff);
                            for (final tr in _local?.getVideoTracks() ?? <MediaStreamTrack>[]) {
                              tr.enabled = !_camOff;
                            }
                          }, active: _camOff),
                          _round(Icons.cameraswitch, () {
                            final v = _local?.getVideoTracks();
                            if (v != null && v.isNotEmpty) Helper.switchCamera(v.first);
                          }),
                        ],
                        if (_phase == _Phase.connected)
                          _round(_sharing ? Icons.stop_screen_share : Icons.screen_share, _toggleShare, active: _sharing),
                        _round(Icons.call_end, () => _finish(t(context, 'callEnded'), signal: true),
                            bg: const Color(0xFFE53935), size: 70),
                      ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
