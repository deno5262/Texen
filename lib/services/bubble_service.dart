import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Floating chat bubble (draws over other apps) shown when a message arrives while TextGen is closed.
class BubbleService {
  static const _key = 'bubbles_on';
  static final String _tok = DateTime.now().microsecondsSinceEpoch.toString();

  static Future<bool> isOn() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload(); // this may run in the push isolate, with an old cache
      if (!(p.getBool(_key) ?? false)) return false;
      // crash guard: show() leaves a mark while it works. A mark that stays for long means the app died
      // inside the bubble code, so switch the bubble off instead of crashing again and losing messages.
      final g = p.getString('bubble_guard');
      if (g != null && g.contains(':')) {
        final at = int.tryParse(g.split(':').last) ?? 0;
        if (!g.startsWith('$_tok:') && DateTime.now().millisecondsSinceEpoch - at > 20000) {
          await p.setBool(_key, false);
          await p.remove('bubble_guard');
          await logErr('The bubble made the app crash, so it was switched off. Turn it on again in Settings to retry.');
          return false;
        }
      }
      // on means: switched on AND Android still lets us draw over other apps (reinstalling resets it)
      return await FlutterOverlayWindow.isPermissionGranted();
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

  static Future<void> logDbg(String e) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('bubble_dbg', e);
    } catch (_) {}
  }

  static Future<String?> lastDbg() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      return p.getString('bubble_dbg');
    } catch (_) {
      return null;
    }
  }

  static Future<void> logErr(String e) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('bubble_err', e.length > 160 ? e.substring(0, 160) : e);
    } catch (_) {}
  }

  static Future<String?> lastErr() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      return p.getString('bubble_err');
    } catch (_) {
      return null;
    }
  }

  /// Shows (or updates) the floating head with a small message pop-up.
  static Future<void> show(String name, {String text = '', String avatar = '', String conv = ''}) async {
    SharedPreferences? gp;
    try {
      if (!await isOn()) return;
      if (!await FlutterOverlayWindow.isPermissionGranted()) return;
      gp = await SharedPreferences.getInstance();
      await gp.setString('bubble_guard', '$_tok:${DateTime.now().millisecondsSinceEpoch}');
      final payload = jsonEncode({'name': name, 'text': text, 'avatar': avatar, 'conv': conv, 'k': DateTime.now().microsecondsSinceEpoch});
      if (await FlutterOverlayWindow.isActive()) {
        await FlutterOverlayWindow.shareData(payload);
        return;
      }
      await FlutterOverlayWindow.showOverlay(
        height: 84,
        width: 84,
        enableDrag: true,
        // top-left origin, so x / y are plain screen coordinates and can be clamped exactly
        alignment: OverlayAlignment.topLeft,
        overlayTitle: 'TextGen',
        overlayContent: 'Chat bubble',
        positionGravity: PositionGravity.none, // stays exactly where it is dropped
      );
      // the overlay's own Flutter engine can take a while to start on a cold phone:
      // send the same message a few times (it ignores repeats) so it is never lost
      for (final ms in [900, 1500, 3000]) {
        await Future.delayed(Duration(milliseconds: ms));
        if (!await FlutterOverlayWindow.isActive()) continue;
        await FlutterOverlayWindow.shareData(payload);
      }
    } catch (e) {
      logErr('show: $e');
    } finally {
      try {
        await gp?.remove('bubble_guard');
      } catch (_) {}
    }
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
  FlutterError.onError = (d) => BubbleService.logErr('ui: ${d.exceptionAsString()}');
  runApp(const MaterialApp(debugShowCheckedModeBanner: false, home: _Bubble()));
}

enum _Mode { head, card, panel }

class _Item {
  final String name, text, avatar, conv;
  int count = 1;
  DateTime time = DateTime.now();
  _Item(this.name, this.text, this.avatar, this.conv);
}

class _Bubble extends StatefulWidget {
  const _Bubble();
  @override
  State<_Bubble> createState() => _BubbleState();
}

class _BubbleState extends State<_Bubble> {
  static const double _head = 84;
  _Mode _mode = _Mode.head;
  final List<_Item> _items = [];
  int _count = 0;
  Timer? _hideCard;
  String _lastK = '';
  double _hx = 0, _hy = 0; // head position (dp, screen coordinates)
  bool _right = true; // card opens to the left when the head is on the right half
  double _sw = 411, _sh = 890; // screen size in dp

  @override
  void initState() {
    super.initState();
    try {
      final v = WidgetsBinding.instance.platformDispatcher.views.first;
      _sw = v.display.size.width / v.devicePixelRatio;
      _sh = v.display.size.height / v.devicePixelRatio;
      if (_sw < 200 || _sh < 300) {
        _sw = 411;
        _sh = 890;
      }
    } catch (e) {
      BubbleService.logErr('screen: $e');
    }
    _restore();
    Future.delayed(const Duration(milliseconds: 800), _restore); // once more, in case the first move came too early
    FlutterOverlayWindow.overlayListener.listen(_onData);
  }

  Future<void> _restore() async {
    try {
      final p = await SharedPreferences.getInstance();
      _hx = p.getDouble('bubble_x') ?? (_sw - _head);
      _hy = p.getDouble('bubble_y') ?? (_sh * 0.35);
    } catch (_) {
      _hx = _sw - _head;
      _hy = _sh * 0.35;
    }
    _clampHead();
    try {
      await FlutterOverlayWindow.moveOverlay(OverlayPosition(_hx, _hy));
      BubbleService.logDbg('screen ${_sw.round()}x${_sh.round()} dp, head at ${_hx.round()},${_hy.round()}');
    } catch (e) {
      BubbleService.logErr('move: $e');
    }
  }

  void _clampHead() {
    _hx = _hx.clamp(0.0, math.max(0.0, _sw - _head)).toDouble();
    _hy = _hy.clamp(0.0, math.max(0.0, _sh - _head)).toDouble();
  }

  Future<void> _saveHead() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setDouble('bubble_x', _hx);
      await p.setDouble('bubble_y', _hy);
    } catch (_) {}
  }

  /// After a drag: keep the head fully on screen, but leave it exactly where the finger put it.
  Future<void> _afterDrag() async {
    if (_mode != _Mode.head) return;
    await Future.delayed(const Duration(milliseconds: 200));
    try {
      final pos = await FlutterOverlayWindow.getOverlayPosition();
      _hx = pos.x;
      _hy = pos.y;
      final ox = _hx, oy = _hy;
      _clampHead();
      if (ox != _hx || oy != _hy) await FlutterOverlayWindow.moveOverlay(OverlayPosition(_hx, _hy));
      _saveHead();
    } catch (_) {}
  }

  double get _cardW => math.min(240.0, _sw * 0.62);

  Future<void> _setMode(_Mode m) async {
    if (m == _mode) return;
    _mode = m;
    if (mounted) setState(() {});
    try {
      if (m == _Mode.head) {
        await FlutterOverlayWindow.resizeOverlay(_head.round(), _head.round(), true);
        await FlutterOverlayWindow.moveOverlay(OverlayPosition(_hx, _hy));
      } else if (m == _Mode.card) {
        _right = _hx > _sw / 2;
        final w = _cardW + _head;
        final x = _right ? (_hx + _head - w).clamp(0.0, _sw - w).toDouble() : _hx.clamp(0.0, _sw - w).toDouble();
        await FlutterOverlayWindow.resizeOverlay(w.round(), _head.round(), true);
        await FlutterOverlayWindow.moveOverlay(OverlayPosition(x, _hy));
      } else {
        await FlutterOverlayWindow.resizeOverlay(_sw.round(), (_sh * 0.62).round(), false);
        await FlutterOverlayWindow.moveOverlay(OverlayPosition(0, 28));
      }
    } catch (_) {}
  }

  void _onData(dynamic d) {
    try {
      final m = jsonDecode('$d') as Map;
      final k = '${m['k'] ?? ''}';
      if (k.isNotEmpty) {
        if (k == _lastK) return;
        _lastK = k;
      }
      final it = _Item('${m['name'] ?? ''}', '${m['text'] ?? ''}', '${m['avatar'] ?? ''}', '${m['conv'] ?? ''}');
      final old = _items.indexWhere((e) => e.conv == it.conv);
      if (old >= 0) it.count = _items.removeAt(old).count + 1;
      _items.insert(0, it);
      _count++;
      if (!mounted) return;
      setState(() {});
      if (_mode == _Mode.panel) return;
      _setMode(_Mode.card);
      _hideCard?.cancel();
      _hideCard = Timer(const Duration(seconds: 6), () {
        if (_mode == _Mode.card) _setMode(_Mode.head);
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _hideCard?.cancel();
    super.dispose();
  }

  Future<void> _open(String conv) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('pending_open', conv);
      await const AndroidIntent(
        action: 'android.intent.action.MAIN',
        package: 'com.texgen.texgen',
        componentName: 'com.texgen.texgen.MainActivity',
        flags: <int>[Flag.FLAG_ACTIVITY_NEW_TASK, Flag.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED],
      ).launch();
    } catch (_) {}
    await FlutterOverlayWindow.closeOverlay();
  }

  void _toggle() {
    HapticFeedback.selectionClick();
    _hideCard?.cancel();
    if (_mode == _Mode.panel) {
      _setMode(_Mode.head);
    } else {
      _count = 0;
      _setMode(_Mode.panel);
    }
  }

  Widget _face(_Item? it, double size) {
    final name = it?.name ?? '';
    final letter = name.isEmpty ? 'T' : name.characters.first.toUpperCase();
    final fallback = Text(letter, style: TextStyle(fontSize: size * 0.4, color: const Color(0xFF4DD0FF), fontWeight: FontWeight.w800));
    return ClipOval(
      child: (it == null || it.avatar.isEmpty)
          ? Center(child: fallback)
          : Image.network(it.avatar, fit: BoxFit.cover, errorBuilder: (_, __, ___) => Center(child: fallback)),
    );
  }

  Widget _headView() {
    final it = _items.isEmpty ? null : _items.first;
    return Listener(
      onPointerUp: (_) => _afterDrag(),
      child: GestureDetector(
        onTap: _toggle,
        onLongPress: () => FlutterOverlayWindow.closeOverlay(),
        child: SizedBox(
          width: _head,
          height: _head,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned.fill(
              child: Container(
                margin: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF0C1626),
                  border: Border.all(color: const Color(0xFF4DD0FF), width: 2.5),
                  boxShadow: const [BoxShadow(color: Color(0x884DD0FF), blurRadius: 12)],
                ),
                child: _face(it, 68),
              ),
            ),
            if (_count > 0 && _mode != _Mode.panel)
              Positioned(
                right: 2,
                top: 2,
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

  Widget _cardView() {
    final it = _items.first;
    return Expanded(
      child: GestureDetector(
        onTap: () => _open(it.conv),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 10),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(18),
            boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 8)],
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.black87, fontWeight: FontWeight.bold, fontSize: 13)),
            Text(it.text, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.black87, fontSize: 14)),
          ]),
        ),
      ),
    );
  }

  Widget _panel() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0B1424),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFF4DD0FF), width: 1.2),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 16)],
      ),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
          child: Row(children: [
            GestureDetector(
              onTap: _toggle,
              child: SizedBox(width: 38, height: 38, child: _face(_items.isEmpty ? null : _items.first, 38)),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text('TextGen', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
            ),
            IconButton(
              icon: const Icon(Icons.keyboard_arrow_up, color: Colors.white70),
              onPressed: _toggle,
            ),
            IconButton(
              icon: const Icon(Icons.close, color: Colors.white70),
              onPressed: () => FlutterOverlayWindow.closeOverlay(),
            ),
          ]),
        ),
        const Divider(height: 1, color: Color(0x33FFFFFF)),
        Expanded(
          child: _items.isEmpty
              ? const Center(child: Text('—', style: TextStyle(color: Colors.white54, fontSize: 22)))
              : ListView(padding: const EdgeInsets.symmetric(vertical: 4), children: [
                  for (final it in _items)
                    ListTile(
                      dense: false,
                      leading: SizedBox(width: 44, height: 44, child: _face(it, 44)),
                      title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                      subtitle: Text(it.text, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white70)),
                      trailing: it.count > 1
                          ? Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(color: const Color(0xFFE53935), borderRadius: BorderRadius.circular(10)),
                              child: Text('${it.count}', style: const TextStyle(color: Colors.white, fontSize: 12)),
                            )
                          : null,
                      onTap: () => _open(it.conv),
                    ),
                ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF4DD0FF), foregroundColor: Colors.black),
              onPressed: () => _open(''),
              child: const Text('TextGen'),
            ),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_mode == _Mode.panel) {
      body = _panel();
    } else if (_mode == _Mode.card && _items.isNotEmpty) {
      body = Row(children: _right ? [_cardView(), _headView()] : [_headView(), _cardView()]);
    } else {
      body = Align(alignment: Alignment.topLeft, child: _headView());
    }
    return Material(color: Colors.transparent, child: body);
  }
}
