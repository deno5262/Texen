import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../models.dart';
import '../widgets/hud.dart';
import 'chat_screen.dart';

const _ch = MethodChannel('textgen/shortcut');

/// Root of the bubble's pull-down window: the REAL chat screen inside a movable, resizable panel.
class BubblePanelApp extends StatelessWidget {
  const BubblePanelApp({super.key});

  @override
  Widget build(BuildContext context) {
    return LangScope(
      notifier: langNotifier,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: hudTheme(),
        color: Colors.transparent,
        home: const _Panel(),
      ),
    );
  }
}

class _Tab {
  final String id, name, avatar;
  final int unread;
  _Tab(this.id, this.name, this.avatar, this.unread);
}

class _Panel extends StatefulWidget {
  const _Panel();
  @override
  State<_Panel> createState() => _PanelState();
}

class _PanelState extends State<_Panel> {
  // distances of the panel from the screen edges (px). Sides stay 0 = full width, like Messenger.
  double _l = 0, _r = 0, _t = -1, _b = -1;
  String? _sel;
  List<_Tab> _tabs = [];
  Timer? _poll;
  ConvInfo? _info;
  String? _loadedFor;

  @override
  void initState() {
    super.initState();
    _init();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refreshTabs());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      _sel = p.getString('bubble_open');
    } catch (_) {}
    await _refreshTabs();
    if (_sel != null) await _select(_sel!);
  }

  Future<void> _refreshTabs() async {
    try {
      final raw = await _ch.invokeMethod<String>('bubbleState');
      final list = (jsonDecode(raw ?? '[]') as List)
          .map((e) => _Tab('${e['id']}', '${e['name']}', '${e['avatar']}', (e['unread'] as num?)?.toInt() ?? 0))
          .toList();
      if (!mounted) return;
      setState(() => _tabs = list);
    } catch (_) {}
  }

  Future<void> _select(String id) async {
    _sel = id;
    try {
      await _ch.invokeMethod('bubbleRead', {'conv': id});
    } catch (_) {}
    if (id.startsWith('_')) return;
    try {
      final info = await ChatRepo.load(id);
      if (!mounted || _sel != id) return;
      setState(() {
        _info = info;
        _loadedFor = id;
      });
    } catch (_) {}
    _refreshTabs();
  }

  void _close() => SystemNavigator.pop();

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final sw = mq.size.width, sh = mq.size.height;
    final kb = mq.viewInsets.bottom;
    if (_t < 0) {
      _t = sh * 0.08;
      _b = sh * 0.10;
    }
    const minW = 240.0, minH = 340.0;
    double t = _t, b = _b, l = _l, r = _r;
    if (kb > 0) b = kb + 4; // keep the panel above the keyboard
    // never smaller than the minimum
    if (sw - l - r < minW) r = (sw - l - minW).clamp(0, sw);
    if (sh - t - b < minH) t = (sh - b - minH).clamp(0, sh);

    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: Stack(children: [
        // empty space around the panel: tap to fold it away
        Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _close, child: const SizedBox())),
        Positioned(
          left: l,
          right: r,
          top: t,
          bottom: b,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Container(
              decoration: BoxDecoration(border: Border.all(color: HC.cyan.withOpacity(0.55)), borderRadius: BorderRadius.circular(18)),
              child: HudBackground(
                child: Stack(children: [
                  Column(children: [
                    _handle(sw, sh),
                    if (_tabs.length > 1) _tabStrip(),
                    Expanded(child: _chat()),
                  ]),
                  _corner(Alignment.topLeft, (dx, dy) => setState(() {
                        _t = (_t + dy).clamp(0, sh - minH);
                        _l = (_l + dx).clamp(0, sw - minW);
                      })),
                  _corner(Alignment.topRight, (dx, dy) => setState(() {
                        _t = (_t + dy).clamp(0, sh - minH);
                        _r = (_r - dx).clamp(0, sw - minW);
                      })),
                  _corner(Alignment.bottomLeft, (dx, dy) => setState(() {
                        _b = (_b - dy).clamp(0, sh - minH);
                        _l = (_l + dx).clamp(0, sw - minW);
                      })),
                  _corner(Alignment.bottomRight, (dx, dy) => setState(() {
                        _b = (_b - dy).clamp(0, sh - minH);
                        _r = (_r - dx).clamp(0, sw - minW);
                      })),
                ]),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  /// The small bar on top: drag it to move the whole panel anywhere on the screen.
  Widget _handle(double sw, double sh) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: (d) => setState(() {
        final w = sw - _l - _r, h = sh - _t - _b;
        _l = (_l + d.delta.dx).clamp(0, sw - w);
        _r = (sw - w - _l).clamp(0, sw);
        _t = (_t + d.delta.dy).clamp(0, sh - h);
        _b = (sh - h - _t).clamp(0, sh);
      }),
      child: SizedBox(
        height: 22,
        child: Center(
          child: Container(
            width: 54,
            height: 5,
            decoration: BoxDecoration(color: HC.cyan.withOpacity(0.8), borderRadius: BorderRadius.circular(3)),
          ),
        ),
      ),
    );
  }

  Widget _tabStrip() {
    return SizedBox(
      height: 58,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        children: [
          for (final t in _tabs)
            GestureDetector(
              onTap: () => _select(t.id),
              child: Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Stack(clipBehavior: Clip.none, children: [
                  Container(
                    width: t.id == _sel ? 46 : 40,
                    height: t.id == _sel ? 46 : 40,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: t.id == _sel ? HC.cyan : Colors.white24, width: t.id == _sel ? 2.5 : 1),
                      image: t.avatar.isNotEmpty ? DecorationImage(image: NetworkImage(t.avatar), fit: BoxFit.cover) : null,
                      color: const Color(0xFF0B1220),
                    ),
                    alignment: Alignment.center,
                    child: t.avatar.isEmpty
                        ? Text(t.name.isEmpty ? '?' : t.name.characters.first.toUpperCase(), style: TextStyle(color: HC.cyan, fontWeight: FontWeight.bold))
                        : null,
                  ),
                  if (t.unread > 0 && t.id != _sel)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(color: const Color(0xFFFF3B30), borderRadius: BorderRadius.circular(9)),
                        child: Text('${t.unread}', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                      ),
                    ),
                ]),
              ),
            ),
        ],
      ),
    );
  }

  Widget _chat() {
    final info = _info;
    if (info == null || _loadedFor != _sel) {
      return const Center(child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2)));
    }
    // its own Navigator, so profile / photo pages the chat opens stay inside the panel;
    // going "back" from the chat itself folds the panel away
    return Navigator(
      key: ValueKey(info.id),
      onGenerateInitialRoutes: (nav, _) => [
        MaterialPageRoute(maintainState: false, builder: (_) => _CloseOnShow(onShow: _close)),
        MaterialPageRoute(builder: (_) => ChatScreen(info: info)),
      ],
    );
  }

  /// A small grip in each corner: drag to make the panel smaller or bigger.
  Widget _corner(Alignment a, void Function(double dx, double dy) onDrag) {
    return Align(
      alignment: a,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (d) => onDrag(d.delta.dx, d.delta.dy),
        child: SizedBox(
          width: 34,
          height: 34,
          child: Align(
            alignment: a,
            child: Container(
              margin: const EdgeInsets.all(5),
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: HC.cyan.withOpacity(0.55), shape: BoxShape.circle),
            ),
          ),
        ),
      ),
    );
  }
}

class _CloseOnShow extends StatefulWidget {
  final VoidCallback onShow;
  const _CloseOnShow({required this.onShow});
  @override
  State<_CloseOnShow> createState() => _CloseOnShowState();
}

class _CloseOnShowState extends State<_CloseOnShow> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onShow());
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}
