import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Typing / UI feedback: a short mechanical "system" click + vibration.
class Fx {
  static bool sound = true;
  static bool haptic = true;
  static final List<AudioPlayer> _pool = [];
  static int _next = 0;

  static Future<void> init() async {
    try {
      final p = await SharedPreferences.getInstance();
      sound = p.getBool('fx_sound') ?? true;
      haptic = p.getBool('fx_haptic') ?? true;
    } catch (_) {}
    try {
      // let sounds mix with music/other apps instead of stopping them
      await AudioPlayer.global.setAudioContext(
        AudioContextConfig(focus: AudioContextConfigFocus.mixWithOthers).build(),
      );
    } catch (_) {}
    for (var i = 0; i < 4; i++) {
      _pool.add(AudioPlayer());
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

  static void _play(String file, double volume) {
    if (!sound || _pool.isEmpty) return;
    final p = _pool[_next++ % _pool.length];
    p
        .play(AssetSource('sounds/$file'), volume: volume, mode: PlayerMode.lowLatency)
        .catchError((_) {});
  }

  /// Every character typed.
  static void key() {
    if (haptic) HapticFeedback.selectionClick();
    _play('key.wav', 0.55);
  }

  /// Every character deleted.
  static void back() {
    if (haptic) HapticFeedback.selectionClick();
    _play('back.wav', 0.45);
  }

  static void tap() {
    if (haptic) HapticFeedback.selectionClick();
    _play('key.wav', 0.35);
  }

  static void send() {
    if (haptic) HapticFeedback.mediumImpact();
    _play('send.wav', 0.7);
  }

  static void receive() {
    if (haptic) HapticFeedback.lightImpact();
    _play('recv.wav', 0.7);
  }
}
