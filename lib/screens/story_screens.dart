import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:video_player/video_player.dart';

import '../l10n.dart';
import '../models.dart';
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

  static Future<bool> add(ImageSource source, {bool video = false, int durationS = 5}) async {
    try {
      final picker = ImagePicker();
      final XFile? x = video
          ? await picker.pickVideo(source: source, maxDuration: const Duration(seconds: 30))
          : await picker.pickImage(source: source, maxWidth: 1440, imageQuality: 82);
      if (x == null) return false;
      final bytes = await x.readAsBytes();
      final me = _db.auth.currentUser!.id;
      final path = '$me/${DateTime.now().microsecondsSinceEpoch}.${video ? 'mp4' : 'jpg'}';
      await Media.upload('stories', path, bytes, video ? 'video/mp4' : (x.mimeType ?? 'image/jpeg'));
      await _db.from('stories').insert({'user_id': me, 'media_path': path, 'media_type': video ? 'video' : 'image', 'duration_s': durationS});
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
  VideoPlayerController? _video;
  int _token = 0; // ignores late callbacks from a story we already left

  StoryGroup get _g => widget.groups[_gi];

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _next();
    });
    _startCurrent();
  }

  @override
  void dispose() {
    _token++;
    _c.dispose();
    _video?.dispose();
    super.dispose();
  }

  Future<void> _startCurrent() async {
    final my = ++_token;
    _c.stop();
    final old = _video;
    _video = null;
    old?.dispose();
    final story = _g.stories[_si];
    if (story['media_type'] == 'video') {
      final vc = VideoPlayerController.networkUrl(Uri.parse(StoryRepo.url(story['media_path'] as String)));
      _video = vc;
      if (mounted) setState(() {});
      try {
        await vc.initialize();
        if (my != _token || !mounted) return;
        final d = vc.value.duration;
        _c.duration = d.inMilliseconds > 0 ? d : const Duration(seconds: 10);
        await vc.play();
        if (mounted) setState(() {});
        _c.forward(from: 0);
      } catch (_) {
        if (my == _token && mounted) {
          _c.duration = const Duration(seconds: 3);
          _c.forward(from: 0);
        }
      }
    } else {
      _c.duration = Duration(seconds: (story['duration_s'] as num?)?.toInt() ?? 5);
      if (mounted) setState(() {});
      _c.forward(from: 0);
    }
  }

  void _next() {
    if (_si + 1 < _g.stories.length) {
      setState(() => _si++);
      _startCurrent();
    } else if (_gi + 1 < widget.groups.length) {
      setState(() {
        _gi++;
        _si = 0;
      });
      _startCurrent();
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
    _startCurrent();
  }

  Future<void> _deleteCurrent() async {
    final s = _g.stories[_si];
    try {
      await _db.from('stories').delete().eq('id', s['id']);
      await _db.storage.from('stories').remove([s['media_path'] as String]);
    } catch (_) {}
    if (mounted) Navigator.pop(context, true);
  }

  void _pause() {
    _c.stop();
    _video?.pause();
  }

  void _resume() {
    _c.forward();
    _video?.play();
  }

  Widget _media(Map<String, dynamic> story) {
    if (story['media_type'] == 'video') {
      final v = _video;
      if (v == null || !v.value.isInitialized) {
        return const Center(child: CircularProgressIndicator(color: HC.cyan));
      }
      return Center(child: AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v)));
    }
    return Image.network(
      StoryRepo.url(story['media_path'] as String),
      fit: BoxFit.contain,
      errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image, color: HC.dim, size: 48)),
      loadingBuilder: (c, child, p) => p == null ? child : const Center(child: CircularProgressIndicator(color: HC.cyan)),
    );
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
        onLongPressStart: (_) => _pause(),
        onLongPressEnd: (_) => _resume(),
        child: Stack(children: [
          Positioned.fill(child: _media(story)),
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
                title: Text(mine ? t(context, 'yourStory') : Nick.of(_g.user),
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
