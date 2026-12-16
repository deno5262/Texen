import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Call ringtone: a built-in sound or an audio file the person picked from the phone.
class Ringtone {
  /// id -> asset file
  static const builtin = <String, String>{
    'ring': 'ring.wav',
    'ring_melody': 'ring_melody.wav',
    'ring_soft': 'ring_soft.wav',
    'ring_marimba': 'ring_marimba.wav',
    'ring_twinkle': 'ring_twinkle.wav',
    'ring_digital': 'ring_digital.wav',
    'ring_retro': 'ring_retro.wav',
  };

  static String label(String id) {
    switch (id) {
      case 'ring':
        return 'Classic';
      case 'ring_melody':
        return 'Melody';
      case 'ring_soft':
        return 'Soft chime';
      case 'ring_marimba':
        return 'Marimba';
      case 'ring_twinkle':
        return 'Twinkle';
      case 'ring_digital':
        return 'Digital';
      case 'ring_retro':
        return 'Retro phone';
      default:
        return id;
    }
  }

  static Future<String> getId() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      return p.getString('ringtone') ?? 'ring';
    } catch (_) {
      return 'ring';
    }
  }

  static Future<String?> customPath() async {
    try {
      final p = await SharedPreferences.getInstance();
      return p.getString('ringtone_path');
    } catch (_) {
      return null;
    }
  }

  static Future<String> customName() async {
    final p = await customPath();
    if (p == null) return '';
    return p.split('/').last;
  }

  static Future<void> setId(String id) async {
    (await SharedPreferences.getInstance()).setString('ringtone', id);
  }

  /// Lets the person choose an audio file (gallery / files). The file is copied into the app's own storage,
  /// so it keeps working even if the original is moved. Returns false if nothing was chosen.
  static Future<bool> pickCustom({String prefKey = 'ringtone', String pathKey = 'ringtone_path'}) async {
    final r = await FilePicker.platform.pickFiles(type: FileType.audio);
    final src = r?.files.single.path;
    if (src == null) return false;
    final dir = await getApplicationDocumentsDirectory();
    final ext = src.contains('.') ? src.split('.').last : 'mp3';
    final dest = '${dir.path}/${pathKey}_${DateTime.now().millisecondsSinceEpoch}.$ext';
    await File(src).copy(dest);
    final p = await SharedPreferences.getInstance();
    final old = p.getString(pathKey);
    await p.setString(pathKey, dest);
    await p.setString(prefKey, 'custom');
    if (old != null && old != dest) {
      try {
        await File(old).delete();
      } catch (_) {}
    }
    return true;
  }

  static Future<Source?> _source(String id, String? customFile) async {
    if (id == 'custom') {
      if (customFile != null && File(customFile).existsSync()) return DeviceFileSource(customFile);
      return AssetSource('sounds/ring.wav');
    }
    final f = builtin[id] ?? 'ring.wav';
    return AssetSource('sounds/$f');
  }

  /// Starts the chosen ringtone on its own player. Loops by default. Call stop() on the result.
  static Future<AudioPlayer?> start({bool loop = true, double volume = 1.0, String? forceId, String? asset}) async {
    try {
      final id = forceId ?? await getId();
      final Source? src = asset != null ? AssetSource('sounds/$asset') : await _source(id, await customPath());
      if (src == null) return null;
      final p = AudioPlayer();
      await p.setAudioContext(AudioContext(
        android: const AudioContextAndroid(
          isSpeakerphoneOn: true,
          stayAwake: true,
          contentType: AndroidContentType.sonification,
          usageType: AndroidUsageType.notificationRingtone,
          audioFocus: AndroidAudioFocus.gainTransientMayDuck,
        ),
        iOS: AudioContextIOS(category: AVAudioSessionCategory.playback),
      ));
      await p.setReleaseMode(loop ? ReleaseMode.loop : ReleaseMode.release);
      await p.setVolume(volume);
      await p.play(src);
      return p;
    } catch (_) {
      return null;
    }
  }

  /// Caller-side tones: 'calling' (other phone not reached yet) and 'ringing' (other phone is ringing).
  static Future<AudioPlayer?> startBack(String name) => start(loop: true, volume: 0.6, asset: '$name.wav');

  static Future<void> stop(AudioPlayer? p) async {
    if (p == null) return;
    try {
      await p.stop();
      await p.dispose();
    } catch (_) {}
  }
}
