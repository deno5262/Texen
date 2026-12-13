import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../models.dart';
import '../widgets/hud.dart';
import '../services/chat_list_repo.dart';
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
    const minW = 200.0, minH = 280.0;
    double t = _t, b = _b, l = _l, r = _r;
    if (sw - l - r < minW) r = (sw - l - minW).clamp(0, sw);
    if (sh - t - b < minH) t = (sh - b - minH).clamp(0, sh);
    if (kb > 0) {
      // keyboard open: keep the panel's size, just lift it above the keyboard
      final h = sh - t - b;
      final bottomEdge = sh - kb - 4;
      if (sh - b > bottomEdge) {
        final nt = bottomEdge - h;
        if (nt >= 0) {
          t = nt;
          b = kb + 4;
        } else {
          t = 0;
          b = kb + 4;
        }
      }
    }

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
    // The chat is laid out at a normal phone width and scaled down when the panel is made smaller,
    // so nothing breaks. Its own Navigator keeps profile / photo pages inside the panel; "back" goes
    // chat -> chat list -> folds the panel away.
    return LayoutBuilder(builder: (context, c) {
      const baseW = 380.0;
      final lw = c.maxWidth < baseW ? baseW : c.maxWidth;
      final scale = c.maxWidth / lw;
      final lh = c.maxHeight / scale;
      final mq = MediaQuery.of(context);
      return FittedBox(
        fit: BoxFit.contain,
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: lw,
          height: lh,
          child: MediaQuery(
            data: mq.copyWith(size: Size(lw, lh), viewInsets: EdgeInsets.zero, padding: EdgeInsets.zero, viewPadding: EdgeInsets.zero),
            child: Navigator(
              key: ValueKey(info.id),
              onGenerateInitialRoutes: (nav, _) => [
                MaterialPageRoute(maintainState: false, builder: (_) => _CloseOnShow(onShow: _close)),
                MaterialPageRoute(builder: (_) => const _PanelChatList()),
                MaterialPageRoute(builder: (_) => ChatScreen(info: info)),
              ],
            ),
          ),
        ),
      );
    });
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


/// All chats, so you can message anybody from the panel (reached with the back arrow of a chat).
class _PanelChatList extends StatefulWidget {
  const _PanelChatList();
  @override
  State<_PanelChatList> createState() => _PanelChatListState();
}

class _PanelChatListState extends State<_PanelChatList> {
  List<ChatPreview> _chats = [];
  bool _loading = true;
  String _q = '';

  String get _me => Supabase.instance.client.auth.currentUser?.id ?? '';

  @override
  void initState() {
    super.initState();
    ChatListRepo.load().then((v) {
      if (mounted) setState(() {
        _chats = v;
        _loading = false;
      });
    }).catchError((_) {
      if (mounted) setState(() => _loading = false);
    });
  }

  String _preview(ChatPreview c) {
    final l = c.last;
    if (l == null) return '';
    final k = l['kind'];
    if (k == 'image') return '📷 Photo';
    if (k == 'voice') return '🎤 Voice message';
    return '${l['body'] ?? ''}';
  }

  @override
  Widget build(BuildContext context) {
    final list = _chats.where((c) => !c.archived && c.info.title(_me).toLowerCase().contains(_q.toLowerCase())).toList();
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.maybePop(context)),
        title: const Text('Chats', style: TextStyle(fontWeight: FontWeight.w800)),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: TextField(
            onChanged: (v) => setState(() => _q = v),
            decoration: InputDecoration(
              hintText: 'Search',
              prefixIcon: const Icon(Icons.search),
              filled: true,
              fillColor: HC.panel2,
              contentPadding: const EdgeInsets.symmetric(vertical: 8),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
            ),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (ctx, i) {
                    final c = list[i];
                    final title = c.info.title(_me);
                    return ListTile(
                      leading: Avatar(url: c.info.avatar(_me), name: title, group: c.info.isGroup),
                      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: c.unread > 0 ? FontWeight.w800 : FontWeight.w600)),
                      subtitle: Text(_preview(c), maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: c.unread > 0
                          ? Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(color: const Color(0xFFFF3B30), borderRadius: BorderRadius.circular(10)),
                              child: Text('${c.unread}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                            )
                          : null,
                      onTap: () => Navigator.push(ctx, MaterialPageRoute(builder: (_) => ChatScreen(info: c.info))),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
