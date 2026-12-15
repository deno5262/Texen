import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Typing / UI feedback: a short mechanical "system" click + vibration.
/// Sounds are preloaded once and replayed instantly, so click and vibration fire together with the key press.
class Fx {
  static bool sound = true; // app sounds: tap, send, receive
  static bool haptic = true; // app vibration
  static bool typeSound = true; // click for every typed character
  static bool typeHaptic = true; // vibration for every typed character

  static final Map<String, AudioPool> _pools = {};

  static const _files = ['key.wav', 'back.wav', 'send.wav', 'recv.wav', 'pop.wav', 'ping.wav'];

  static Future<void> init() async {
    try {
      final p = await SharedPreferences.getInstance();
      sound = p.getBool('fx_sound') ?? true;
      haptic = p.getBool('fx_haptic') ?? true;
      typeSound = p.getBool('fx_type_sound') ?? true;
      typeHaptic = p.getBool('fx_type_haptic') ?? true;
    } catch (_) {}
    try {
      // let sounds mix with music/other apps instead of stopping them
      await AudioPlayer.global.setAudioContext(
        AudioContextConfig(focus: AudioContextConfigFocus.mixWithOthers).build(),
      );
    } catch (_) {}
    for (final f in _files) {
      try {
        // an AudioPool keeps several ready-to-fire players, so very fast key presses never get lost
        _pools[f] = await AudioPool.createFromAsset(
          path: 'sounds/$f',
          maxPlayers: (f == 'key.wav' || f == 'back.wav') ? 10 : 3,
        );
      } catch (_) {}
    }
  }

  static Future<void> setSound(bool v) async {
    sound = v;
    (await SharedPreferences.getInstance()).setBool('fx_sound', v);
  }

  static Future<void> setHaptic(bool v) async {
    haptic = v;
    (await SharedPreferences.getInstance()).setBool('fx_haptic', v);
  }

  static Future<void> setTypeSound(bool v) async {
    typeSound = v;
    (await SharedPreferences.getInstance()).setBool('fx_type_sound', v);
  }

  static Future<void> setTypeHaptic(bool v) async {
    typeHaptic = v;
    (await SharedPreferences.getInstance()).setBool('fx_type_haptic', v);
  }

  static void _play(String file, double volume) {
    final pool = _pools[file];
    if (pool == null) return;
    try {
      pool.start(volume: volume).catchError((_) => () async {});
    } catch (_) {}
  }

  static int _lastKeyMs = 0;

  /// Ignores a second call that arrives within a few ms (some keyboards report one key press twice).
  static bool _dup() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastKeyMs < 25) return true;
    _lastKeyMs = now;
    return false;
  }

  // ms decides the strength: short = light tick, long = firm
  static void _vib(int ms, int amp) {
    if (ms >= 20) {
      HapticFeedback.mediumImpact();
    } else if (ms >= 12) {
      HapticFeedback.lightImpact();
    } else {
      HapticFeedback.selectionClick();
    }
  }

  /// Every character typed.
  static void key() {
    if (_dup()) return;
    if (typeHaptic) _vib(12, 90);
    if (typeSound) _play('key.wav', 0.55);
  }

  /// Every character deleted.
  static void back() {
    if (_dup()) return;
    if (typeHaptic) _vib(10, 70);
    if (typeSound) _play('back.wav', 0.45);
  }

  static void tap() {
    if (haptic) _vib(10, 70);
    if (sound) _play('key.wav', 0.35);
  }

  static void send() {
    if (haptic) _vib(25, 140);
    if (sound) _play('send.wav', 0.7);
  }

  static void receive() {
    if (haptic) _vib(18, 100);
    if (sound) _play('recv.wav', 0.7);
  }

  /// Notification tones the person can choose from.
  static const tones = [
    'system', 'ping', 'chime', 'bell', 'drop', 'knock', 'pulse', 'sparkle',
    'marimba', 'glass', 'xylo', 'bubble', 'coin', 'whistle', 'harp', 'tick', 'echo', 'doorbell', 'melody', 'soft',
    'custom', 'off',
  ];

  static Future<String?> customTonePath() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      return p.getString('notif_tone_path');
    } catch (_) {
      return null;
    }
  }

  /// Tone for a chat: the chat's own choice if it has one, otherwise the global tone.
  static Future<String> getTone({String? conv}) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      if (conv != null) {
        final c = p.getString('tone_$conv');
        if (c != null && c.isNotEmpty) return c;
      }
      return p.getString('notif_tone') ?? 'system';
    } catch (_) {
      return 'system';
    }
  }

  static Future<void> setConvTone(String conv, String? v) async {
    final p = await SharedPreferences.getInstance();
    if (v == null || v.isEmpty) {
      await p.remove('tone_$conv');
    } else {
      await p.setString('tone_$conv', v);
    }
  }

  static Future<void> setTone(String v) async {
    (await SharedPreferences.getInstance()).setString('notif_tone', v);
  }

  /// Plays a tone on its own player (works in the push isolate too, no init needed).
  static Future<void> playTone(String tone) async {
    if (tone == 'off' || tone == 'system') return;
    try {
      final p = AudioPlayer();
      await p.setAudioContext(AudioContextConfig(focus: AudioContextConfigFocus.mixWithOthers).build());
      p.onPlayerComplete.listen((_) => p.dispose());
      if (tone == 'custom') {
        final path = await customTonePath();
        if (path == null || !File(path).existsSync()) return;
        await p.play(DeviceFileSource(path), volume: 0.9);
      } else {
        await p.play(AssetSource('sounds/$tone.wav'), volume: 0.9);
      }
    } catch (_) {}
  }

  /// A message from a chat other than the one that is open.
  static void ping() {
    if (haptic) _vib(30, 160);
    if (sound) _play('ping.wav', 0.8);
  }

  /// Balloon burst (hold-to-grow emoji went too far).
  static void pop() {
    HapticFeedback.heavyImpact();
    _play('pop.wav', 0.9);
  }

  static AudioPlayer? _inflate;

  /// Rubbery balloon-stretching sound while the emoji grows. rate goes up as it gets bigger.
  static Future<void> inflateStart() async {
    if (!sound) return;
    try {
      await inflateStop();
      final p = AudioPlayer();
      _inflate = p;
      await p.setReleaseMode(ReleaseMode.loop);
      await p.setVolume(0.55);
      await p.setPlaybackRate(0.8);
      await p.play(AssetSource('sounds/inflate.wav'));
    } catch (_) {}
  }

  static void inflateRate(double r) {
    try {
      _inflate?.setPlaybackRate(r);
    } catch (_) {}
  }

  static Future<void> inflateStop() async {
    final p = _inflate;
    _inflate = null;
    if (p == null) return;
    try {
      await p.stop();
      await p.dispose();
    } catch (_) {}
  }
}
