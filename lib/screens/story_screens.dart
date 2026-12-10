import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../services/media_service.dart';
import '../widgets/hud.dart';

final _db = Supabase.instance.client;

class StoryGroup {
  final Map<String, dynamic> user;
  final List<Map<String, dynamic>> stories; // oldest first
  StoryGroup(this.user, this.stories);
  String get userId => user['id'] as String;
}

class StoryRepo {
  static Future<List<StoryGroup>> load() async {
    final since = DateTime.now().toUtc().subtract(const Duration(hours: 24)).toIso8601String();
    final rows = await _db.from('stories').select('*, profiles(*)').gte('created_at', since).order('created_at');
    final by = <String, StoryGroup>{};
    for (final r in rows) {
      final uid = r['user_id'] as String;
      final g = by.putIfAbsent(uid, () => StoryGroup(Map<String, dynamic>.from(r['profiles'] as Map), []));
      g.stories.add(Map<String, dynamic>.from(r));
    }
    final me = _db.auth.currentUser!.id;
    final list = by.values.toList();
    // my own story first, then newest activity
    list.sort((a, b) {
      if (a.userId == me) return -1;
      if (b.userId == me) return 1;
      return (b.stories.last['created_at'] as String).compareTo(a.stories.last['created_at'] as String);
    });
    return list;
  }

  static String url(String path) => _db.storage.from('stories').getPublicUrl(path);

  static Future<bool> add(ImageSource source) async {
    try {
      final x = await ImagePicker().pickImage(source: source, maxWidth: 1440, imageQuality: 82);
      if (x == null) return false;
      final bytes = await x.readAsBytes();
      final me = _db.auth.currentUser!.id;
      final path = '$me/${DateTime.now().microsecondsSinceEpoch}.jpg';
      await Media.upload('stories', path, bytes, x.mimeType ?? 'image/jpeg');
      await _db.from('stories').insert({'user_id': me, 'media_path': path});
      return true;
    } catch (_) {
      return false;
    }
  }
}

class StoryViewer extends StatefulWidget {
  final List<StoryGroup> groups;
  final int start;
  const StoryViewer({super.key, required this.groups, required this.start});
  @override
  State<StoryViewer> createState() => _StoryViewerState();
}

class _StoryViewerState extends State<StoryViewer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 5));
  late int _gi = widget.start;
  int _si = 0;

  StoryGroup get _g => widget.groups[_gi];

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _next();
    });
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _restart() {
    _c.forward(from: 0);
  }

  void _next() {
    if (_si + 1 < _g.stories.length) {
      setState(() => _si++);
      _restart();
    } else if (_gi + 1 < widget.groups.length) {
      setState(() {
        _gi++;
        _si = 0;
      });
      _restart();
    } else {
      Navigator.pop(context);
    }
  }

  void _prev() {
    if (_si > 0) {
      setState(() => _si--);
    } else if (_gi > 0) {
      setState(() {
        _gi--;
        _si = widget.groups[_gi].stories.length - 1;
      });
    }
    _restart();
  }

  Future<void> _deleteCurrent() async {
    final s = _g.stories[_si];
    try {
      await _db.from('stories').delete().eq('id', s['id']);
    } catch (_) {}
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final story = _g.stories[_si];
    final mine = _g.userId == _db.auth.currentUser!.id;
    final created = DateTime.parse(story['created_at'] as String).toLocal();
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          if (d.globalPosition.dx < MediaQuery.of(context).size.width / 3) {
            _prev();
          } else {
            _next();
          }
        },
        onLongPressStart: (_) => _c.stop(),
        onLongPressEnd: (_) => _c.forward(),
        child: Stack(children: [
          Positioned.fill(
            child: Image.network(
              StoryRepo.url(story['media_path'] as String),
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image, color: HC.dim, size: 48)),
              loadingBuilder: (c, child, p) =>
                  p == null ? child : const Center(child: CircularProgressIndicator(color: HC.cyan)),
            ),
          ),
          SafeArea(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: AnimatedBuilder(
                  animation: _c,
                  builder: (_, __) => Row(children: [
                    for (var i = 0; i < _g.stories.length; i++)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: LinearProgressIndicator(
                            value: i < _si ? 1.0 : (i == _si ? _c.value : 0.0),
                            minHeight: 3,
                            color: Colors.white,
                            backgroundColor: Colors.white24,
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
              ListTile(
                leading: Avatar(url: _g.user['avatar_url'] as String?, name: _g.user['display_name'] as String, radius: 18),
                title: Text(mine ? t(context, 'yourStory') : (_g.user['display_name'] as String),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                subtitle: Text(DateFormat.jm().format(created), style: const TextStyle(color: Colors.white70)),
                trailing: mine
                    ? IconButton(icon: const Icon(Icons.delete_outline, color: Colors.white), onPressed: _deleteCurrent)
                    : IconButton(icon: const Icon(Icons.close, color: Colors.white), onPressed: () => Navigator.pop(context)),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
