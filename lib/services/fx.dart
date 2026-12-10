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

  static final Map<String, List<AudioPlayer>> _pools = {};
  static final Map<String, int> _next = {};

  static const _files = ['key.wav', 'back.wav', 'send.wav', 'recv.wav'];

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
      final list = <AudioPlayer>[];
      final n = (f == 'key.wav' || f == 'back.wav') ? 8 : 1;
      for (var i = 0; i < n; i++) {
        try {
          final pl = AudioPlayer();
          await pl.setPlayerMode(PlayerMode.lowLatency);
          await pl.setReleaseMode(ReleaseMode.stop);
          await pl.setSource(AssetSource('sounds/$f'));
          list.add(pl);
        } catch (_) {}
      }
      _pools[f] = list;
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

  static final Map<AudioPlayer, int> _lastUse = {};

  static void _play(String file, double volume) {
    final pool = _pools[file];
    if (pool == null || pool.isEmpty) return;
    final i = (_next[file] ?? 0);
    _next[file] = i + 1;
    final p = pool[i % pool.length];
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _lastUse[p] ?? 0;
    _lastUse[p] = now;
    try {
      p.setVolume(volume);
      // a player is reused only after 7 other key presses, so it has normally finished; rewind it only if it was used a while ago
      if (now - last > 250) p.stop();
      p.resume();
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
}
