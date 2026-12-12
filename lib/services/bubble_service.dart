import 'dart:async';
import 'dart:convert';

import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Floating chat bubble (draws over other apps) shown when a message arrives while TextGen is closed.
class BubbleService {
  static const _key = 'bubbles_on';

  static Future<bool> isOn() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload(); // this may run in the push isolate, with an old cache
      return p.getBool(_key) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Turns the feature on/off. Returns false if Android permission was not granted.
  static Future<bool> setOn(bool on) async {
    final p = await SharedPreferences.getInstance();
    if (!on) {
      await p.setBool(_key, false);
      await hide();
      return true;
    }
    var ok = false;
    try {
      ok = await FlutterOverlayWindow.isPermissionGranted();
      if (!ok) ok = (await FlutterOverlayWindow.requestPermission()) ?? false;
    } catch (_) {}
    await p.setBool(_key, ok);
    return ok;
  }

  /// Shows (or updates) the floating head with a small message pop-up.
  static Future<void> show(String name, {String text = '', String avatar = '', String conv = ''}) async {
    try {
      if (!await isOn()) return;
      if (!await FlutterOverlayWindow.isPermissionGranted()) return;
      final payload = jsonEncode({'name': name, 'text': text, 'avatar': avatar, 'conv': conv});
      if (await FlutterOverlayWindow.isActive()) {
        await FlutterOverlayWindow.shareData(payload);
        return;
      }
      await FlutterOverlayWindow.showOverlay(
        height: 96,
        width: 300,
        enableDrag: true,
        alignment: OverlayAlignment.centerRight,
        overlayTitle: 'TextGen',
        overlayContent: 'Chat bubble',
        positionGravity: PositionGravity.auto,
      );
      await Future.delayed(const Duration(milliseconds: 700));
      await FlutterOverlayWindow.shareData(payload);
    } catch (_) {}
  }

  /// The chat the user tapped on the bubble (opened by the app when it comes to the front).
  static Future<String?> takePending() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final v = p.getString('pending_open');
      if (v != null && v.isNotEmpty) await p.remove('pending_open');
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  static Future<void> hide() async {
    try {
      if (await FlutterOverlayWindow.isActive()) await FlutterOverlayWindow.closeOverlay();
    } catch (_) {}
  }
}

/// Entry point of the bubble itself (runs in its own small Flutter view).
void bubbleMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(debugShowCheckedModeBanner: false, home: _Bubble()));
}

class _Bubble extends StatefulWidget {
  const _Bubble();
  @override
  State<_Bubble> createState() => _BubbleState();
}

class _BubbleState extends State<_Bubble> {
  String _name = '';
  String _text = '';
  String _avatar = '';
  String _conv = '';
  int _count = 0;
  bool _card = false;
  Timer? _hideCard;

  @override
  void initState() {
    super.initState();
    FlutterOverlayWindow.overlayListener.listen((d) {
      try {
        final m = jsonDecode('$d') as Map;
        if (!mounted) return;
        setState(() {
          _name = '${m['name'] ?? ''}';
          _text = '${m['text'] ?? ''}';
          _avatar = '${m['avatar'] ?? ''}';
          _conv = '${m['conv'] ?? ''}';
          _count++;
          _card = true;
        });
        FlutterOverlayWindow.resizeOverlay(300, 96, true);
        _hideCard?.cancel();
        _hideCard = Timer(const Duration(seconds: 6), () {
          if (!mounted) return;
          setState(() => _card = false);
          FlutterOverlayWindow.resizeOverlay(84, 84, true);
        });
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _hideCard?.cancel();
    super.dispose();
  }

  Future<void> _open() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('pending_open', _conv);
      await const AndroidIntent(
        action: 'android.intent.action.MAIN',
        package: 'com.texgen.texgen',
        componentName: 'com.texgen.texgen.MainActivity',
        flags: <int>[Flag.FLAG_ACTIVITY_NEW_TASK, Flag.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED],
      ).launch();
    } catch (_) {}
    await FlutterOverlayWindow.closeOverlay();
  }

  Widget _head() {
    final letter = _name.isEmpty ? 'T' : _name.characters.first.toUpperCase();
    final fallback = Text(letter, style: const TextStyle(fontSize: 30, color: Color(0xFF4DD0FF), fontWeight: FontWeight.w800));
    return Listener(
      onPointerUp: (_) async {
        await Future.delayed(const Duration(milliseconds: 250));
        try {
          final pos = await FlutterOverlayWindow.getOverlayPosition();
          if (pos.y < 40) await FlutterOverlayWindow.moveOverlay(OverlayPosition(pos.x, 40));
        } catch (_) {}
      },
      child: GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        _open();
      },
      onLongPress: () => FlutterOverlayWindow.closeOverlay(),
      child: SizedBox(
        width: 76,
        height: 76,
        child: Stack(clipBehavior: Clip.none, children: [
          Positioned.fill(
            child: Container(
              margin: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF0C1626),
                border: Border.all(color: const Color(0xFF4DD0FF), width: 2.5),
                boxShadow: const [BoxShadow(color: Color(0x884DD0FF), blurRadius: 12)],
              ),
              child: ClipOval(
                child: _avatar.isEmpty
                    ? Center(child: fallback)
                    : Image.network(_avatar, fit: BoxFit.cover, errorBuilder: (_, __, ___) => Center(child: fallback)),
              ),
            ),
          ),
          if (_count > 0)
            Positioned(
              right: 0,
              top: 0,
              child: Container(
                constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                padding: const EdgeInsets.symmetric(horizontal: 5),
                alignment: Alignment.center,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFFE53935)),
                child: Text('$_count', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
              ),
            ),
        ]),
      ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Align(
        alignment: Alignment.centerRight,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (_card)
            Flexible(
              child: GestureDetector(
                onTap: _open,
                child: Container(
                  margin: const EdgeInsets.only(right: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 8)],
                  ),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.black87, fontWeight: FontWeight.bold, fontSize: 13)),
                    Text(_text, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.black87, fontSize: 14)),
                  ]),
                ),
              ),
            ),
          _head(),
        ]),
      ),
    );
  }
}
