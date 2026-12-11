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

  static Future<void> show(String name) async {
    try {
      if (!await isOn()) return;
      if (!await FlutterOverlayWindow.isPermissionGranted()) return;
      if (await FlutterOverlayWindow.isActive()) {
        await FlutterOverlayWindow.shareData(name);
        return;
      }
      await FlutterOverlayWindow.showOverlay(
        height: 170,
        width: 170,
        enableDrag: true,
        overlayTitle: 'TextGen',
        overlayContent: 'Chat bubble',
        positionGravity: PositionGravity.auto,
      );
      await Future.delayed(const Duration(milliseconds: 500));
      await FlutterOverlayWindow.shareData(name);
    } catch (_) {}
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

  @override
  void initState() {
    super.initState();
    FlutterOverlayWindow.overlayListener.listen((d) {
      if (mounted) setState(() => _name = '$d');
    });
  }

  Future<void> _open() async {
    try {
      await const AndroidIntent(
        action: 'android.intent.action.MAIN',
        package: 'com.texgen.texgen',
        category: 'android.intent.category.LAUNCHER',
        flags: <int>[Flag.FLAG_ACTIVITY_NEW_TASK],
      ).launch();
    } catch (_) {}
    await FlutterOverlayWindow.closeOverlay();
  }

  @override
  Widget build(BuildContext context) {
    final letter = _name.isEmpty ? 'T' : _name.characters.first.toUpperCase();
    return Material(
      color: Colors.transparent,
      child: Center(
        child: GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            _open();
          },
          child: Stack(clipBehavior: Clip.none, children: [
            Container(
              width: 120,
              height: 120,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF0C1626),
                border: Border.all(color: const Color(0xFF4DD0FF), width: 3),
                boxShadow: const [BoxShadow(color: Color(0x884DD0FF), blurRadius: 18)],
              ),
              child: Text(letter, style: const TextStyle(fontSize: 48, color: Color(0xFF4DD0FF), fontWeight: FontWeight.w800)),
            ),
            Positioned(
              right: 4,
              top: 4,
              child: Container(
                width: 28,
                height: 28,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFFE53935)),
                child: const Icon(Icons.chat_bubble, size: 15, color: Colors.white),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
