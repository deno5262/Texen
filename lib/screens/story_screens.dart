import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:video_player/video_player.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/chat_list_repo.dart';
import '../config.dart';
import '../services/dm_service.dart';
import '../services/fx.dart';
import '../services/media_service.dart';
import '../widgets/hud.dart';

final _db = Supabase.instance.client;

class StoryGroup {
  final Map<String, dynamic> user;
  final List<Map<String, dynamic>> stories; // oldest first
  StoryGroup(this.user, this.stories);
  String get userId => user['id'] as String;
  bool get seen => stories.every((r) => StoryRepo.seen.contains(r['id']));
  String? get cover => stories.isEmpty ? null : stories.last['media_path'] as String?;
  bool get coverIsVideo => stories.isNotEmpty && stories.last['media_type'] == 'video';
}

class StoryRepo {
  static const maxBytes = 50 * 1024 * 1024; // storage limit of the server

  /// ids of stories this user already watched (drives the ring colour)
  static final Set<String> seen = {};

  static Future<List<StoryGroup>> load() async {
    try {
      final v = await _db.from('story_views').select('story_id').eq('viewer_id', _db.auth.currentUser!.id);
      seen.addAll([for (final r in v) r['story_id'] as String]);
    } catch (_) {}
    final since = DateTime.now().toUtc().subtract(const Duration(hours: 24)).toIso8601String();
    final rows = await _db.from('stories').select('*, profiles!stories_user_id_fkey(*)').gte('created_at', since).order('created_at');
    final by = <String, StoryGroup>{};
    for (final r in rows) {
      final uid = r['user_id'] as String;
      final g = by.putIfAbsent(uid, () => StoryGroup(Map<String, dynamic>.from(r['profiles'] as Map), []));
      g.stories.add(Map<String, dynamic>.from(r));
    }
    final me = _db.auth.currentUser!.id;
    final list = by.values.toList();
    list.sort((a, b) {
      if (a.userId == me) return -1;
      if (b.userId == me) return 1;
      return (b.stories.last['created_at'] as String).compareTo(a.stories.last['created_at'] as String);
    });
    return list;
  }

  static String url(String path) => _db.storage.from('stories').getPublicUrl(path);

  /// Step 1: choose the photo / video. Nothing is posted yet.
  static Future<XFile?> pickMedia(ImageSource source, bool video) async {
    final picker = ImagePicker();
    if (video) {
      return picker.pickVideo(source: source, maxDuration: const Duration(minutes: 2));
    }
    return picker.pickImage(source: source, maxWidth: 1600, imageQuality: 85);
  }

  /// Step 2 (after the person pressed "Post"). Throws a readable String on failure.
  static Future<void> post(XFile x, {required bool video, required int durationS}) async {
    final len = await x.length();
    if (len > maxBytes) throw 'tooBig';
    final bytes = await x.readAsBytes();
    final me = _db.auth.currentUser!.id;
    final lower = x.path.toLowerCase();
    final ext = video ? (lower.endsWith('.mov') ? 'mov' : 'mp4') : 'jpg';
    final path = '$me/${DateTime.now().microsecondsSinceEpoch}.$ext';
    final ct = video ? (ext == 'mov' ? 'video/quicktime' : 'video/mp4') : 'image/jpeg';
    await Media.upload('stories', path, bytes, ct);
    await _db.from('stories').insert({
      'user_id': me,
      'media_path': path,
      'media_type': video ? 'video' : 'image',
      'duration_s': durationS,
    });
  }
}

/// Uploads a story in the background and reports real progress (0..1).
class StoryUploader extends ChangeNotifier {
  StoryUploader._();
  static final instance = StoryUploader._();

  double? progress; // null = nothing uploading
  String? lastError;
  bool justDone = false;
  bool get busy => progress != null;

  Future<void> start(XFile x, {required bool video, required int durationS}) async {
    if (busy) return;
    progress = 0;
    lastError = null;
    justDone = false;
    notifyListeners();
    try {
      final db = Supabase.instance.client;
      final len = await x.length();
      if (len > StoryRepo.maxBytes) throw 'tooBig';
      final me = db.auth.currentUser!.id;
      final lower = x.path.toLowerCase();
      final ext = video ? (lower.endsWith('.mov') ? 'mov' : 'mp4') : 'jpg';
      final path = '$me/${DateTime.now().microsecondsSinceEpoch}.$ext';
      final ct = video ? (ext == 'mov' ? 'video/quicktime' : 'video/mp4') : 'image/jpeg';
      final token = db.auth.currentSession?.accessToken ?? AppConfig.supabaseAnonKey;

      final client = HttpClient();
      final req = await client.postUrl(Uri.parse('${AppConfig.supabaseUrl}/storage/v1/object/stories/$path'));
      req.headers.set('Authorization', 'Bearer $token');
      req.headers.set('apikey', AppConfig.supabaseAnonKey);
      req.headers.set('Content-Type', ct);
      req.contentLength = len;
      var sent = 0;
      await for (final chunk in File(x.path).openRead()) {
        req.add(chunk);
        sent += chunk.length;
        await req.flush();
        progress = (sent / len).clamp(0.0, 0.97).toDouble();
        notifyListeners();
      }
      final res = await req.close();
      final body = await res.transform(const SystemEncoding().decoder).join();
      client.close();
      if (res.statusCode < 200 || res.statusCode >= 300) throw 'upload ${res.statusCode} $body';
      await db.from('stories').insert({
        'user_id': me,
        'media_path': path,
        'media_type': video ? 'video' : 'image',
        'duration_s': durationS,
      });
      justDone = true;
      Fx.ping();
    } catch (e) {
      lastError = '$e';
    }
    progress = null;
    notifyListeners();
  }
}

// ---------------------------------------------------------------- compose
class StoryComposeScreen extends StatefulWidget {
  final XFile file;
  final bool video;
  const StoryComposeScreen({super.key, required this.file, required this.video});
  @override
  State<StoryComposeScreen> createState() => _StoryComposeScreenState();
}

class _StoryComposeScreenState extends State<StoryComposeScreen> {
  int _seconds = 15;
  bool _busy = false;
  String? _error;
  VideoPlayerController? _vc;

  @override
  void initState() {
    super.initState();
    if (widget.video) {
      _vc = VideoPlayerController.file(File(widget.file.path))
        ..initialize().then((_) {
          if (!mounted) return;
          _vc!.setLooping(true);
          _vc!.play();
          setState(() {});
        }).catchError((_) {});
    }
  }

  @override
  void dispose() {
    _vc?.dispose();
    super.dispose();
  }

  Future<void> _post() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if ((await widget.file.length()) > StoryRepo.maxBytes) throw 'tooBig';
      // upload continues in the background; the progress shows on the "story" button at the top
      StoryUploader.instance.start(widget.file, video: widget.video, durationS: _seconds);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e == 'tooBig' ? t(context, 'sTooBig') : '${t(context, 'failed')}: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _vc;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(
          child: widget.video
              ? (v != null && v.value.isInitialized
                  ? Center(child: AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v)))
                  : Center(child: CircularProgressIndicator(color: HC.cyan)))
              : Image.file(File(widget.file.path), fit: BoxFit.contain),
        ),
        SafeArea(
          child: Column(children: [
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: _busy ? null : () => Navigator.pop(context, false),
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              color: const Color(0xCC000000),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (!widget.video) ...[
                  Text(t(context, 'storyDuration'), style: const TextStyle(color: Colors.white70)),
                  const SizedBox(height: 8),
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    for (final n in [5, 15, 30])
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: ChoiceChip(
                          label: Text('$n ${t(context, 'secondsShort')}'),
                          selected: _seconds == n,
                          selectedColor: HC.cyan,
                          labelStyle: TextStyle(color: _seconds == n ? Colors.black : Colors.white),
                          onSelected: _busy ? null : (_) => setState(() => _seconds = n),
                        ),
                      ),
                  ]),
                ] else if (v != null && v.value.isInitialized)
                  Text('${t(context, 'sVideoLen')}: ${v.value.duration.inSeconds}s',
                      style: const TextStyle(color: Colors.white70)),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_error!, style: TextStyle(color: HC.red)),
                  ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton.icon(
                    onPressed: _busy ? null : _post,
                    icon: _busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                        : const Icon(Icons.send_rounded),
                    label: Text(_busy ? t(context, 'sPosting') : t(context, 'sPost')),
                    style: ElevatedButton.styleFrom(backgroundColor: HC.cyan, foregroundColor: Colors.black),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- viewer
class StoryViewer extends StatefulWidget {
  final List<StoryGroup> groups;
  final int start;
  const StoryViewer({super.key, required this.groups, required this.start});
  @override
  State<StoryViewer> createState() => _StoryViewerState();
}

class _StoryViewerState extends State<StoryViewer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 5),
      // keep the real length even when the phone has animations switched off (otherwise a 30 s story lasts 1 s)
      animationBehavior: AnimationBehavior.preserve);
  late int _gi = widget.start;
  int _si = 0;
  VideoPlayerController? _video;
  int _token = 0; // ignores late callbacks from a story we already left
  final _reply = TextEditingController();
  final _focus = FocusNode();
  final Set<String> _liked = {};
  final Set<String> _favs = {};
  String _reactEmoji = '❤️';
  bool _heart = false;
  DateTime _shownAt = DateTime.now();

  String get _me => _db.auth.currentUser!.id;
  StoryGroup get _g => widget.groups[_gi];
  bool get _mine => _g.userId == _me;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _next();
    });
    _focus.addListener(() {
      if (_focus.hasFocus) {
        _pause();
      } else {
        _resume();
      }
    });
    _loadLikes();
    _loadFavs();
    _startCurrent();
  }

  @override
  void dispose() {
    _token++;
    _c.dispose();
    _video?.dispose();
    _reply.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _loadLikes() async {
    try {
      final rows = await _db.from('story_likes').select('story_id').eq('user_id', _me);
      if (mounted) setState(() => _liked.addAll([for (final r in rows) r['story_id'] as String]));
    } catch (_) {}
  }

  Future<void> _loadFavs() async {
    try {
      final rows = await _db.from('story_favorites').select('story_id').eq('user_id', _me);
      if (mounted) setState(() => _favs.addAll([for (final r in rows) r['story_id'] as String]));
    } catch (_) {}
  }

  Future<void> _toggleFav() async {
    final id = _g.stories[_si]['id'] as String;
    HapticFeedback.selectionClick();
    try {
      if (_favs.contains(id)) {
        setState(() => _favs.remove(id));
        await _db.from('story_favorites').delete().eq('story_id', id).eq('user_id', _me);
      } else {
        setState(() => _favs.add(id));
        await _db.from('story_favorites').upsert({'story_id': id, 'user_id': _me}, onConflict: 'story_id,user_id');
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'sFavSaved'))));
      }
    } catch (_) {}
  }

  Future<void> _react(String emoji) async {
    final id = _g.stories[_si]['id'] as String;
    HapticFeedback.mediumImpact();
    setState(() {
      _liked.add(id);
      _reactEmoji = emoji;
      _heart = true;
    });
    Future.delayed(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _heart = false);
    });
    try {
      await _db.from('story_likes').upsert({'story_id': id, 'user_id': _me, 'emoji': emoji}, onConflict: 'story_id,user_id');
    } catch (_) {}
  }

  Future<void> _pickReaction() async {
    _pause();
    final e = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            for (final x in const ['❤️', '😂', '😮', '😢', '😡', '👍'])
              GestureDetector(
                onTap: () => Navigator.pop(ctx, x),
                child: Text(x, style: const TextStyle(fontSize: 34)),
              ),
          ]),
        ),
      ),
    );
    if (e != null) await _react(e);
    _resume();
  }

  Future<void> _comments() async {
    _pause();
    final id = _g.stories[_si]['id'] as String;
    final ctl = TextEditingController();
    List<Map<String, dynamic>> rows = [];
    Future<void> load(StateSetter set) async {
      try {
        final r = await _db
            .from('story_comments')
            .select('body, created_at, user_id, profiles!story_comments_user_id_fkey(display_name, avatar_url)')
            .eq('story_id', id)
            .order('created_at');
        rows = [for (final x in r) Map<String, dynamic>.from(x)];
      } catch (_) {}
      set(() {});
    }

    var first = true;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: HC.panel,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        if (first) {
          first = false;
          load(set);
        }
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.6,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Text('${t(ctx, 'sComments')} (${rows.length})',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ),
              Expanded(
                child: rows.isEmpty
                    ? Center(child: Text(t(ctx, 'sNoComments'), style: TextStyle(color: HC.dim)))
                    : ListView(children: [
                        for (final r in rows)
                          ListTile(
                            leading: Avatar(
                                url: (r['profiles'] as Map?)?['avatar_url'] as String?,
                                name: ((r['profiles'] as Map?)?['display_name'] as String?) ?? '?',
                                radius: 18),
                            title: Text(((r['profiles'] as Map?)?['display_name'] as String?) ?? '',
                                style: TextStyle(color: HC.dim, fontSize: 12)),
                            subtitle: Text(r['body'] as String, style: TextStyle(color: HC.text, fontSize: 15)),
                          ),
                      ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: ctl,
                      decoration: InputDecoration(hintText: t(ctx, 'sCommentHint')),
                      onSubmitted: (_) {},
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.send, color: HC.cyan),
                    onPressed: () async {
                      final text = ctl.text.trim();
                      if (text.isEmpty) return;
                      ctl.clear();
                      try {
                        await _db.from('story_comments').insert({'story_id': id, 'user_id': _me, 'body': text});
                      } catch (_) {}
                      await load(set);
                    },
                  ),
                ]),
              ),
            ]),
          ),
        );
      }),
    );
    _resume();
  }

  /// Share the story to other apps (WhatsApp, Facebook, …).
  Future<void> _shareOut() async {
    _pause();
    final story = _g.stories[_si];
    try {
      if (story['media_type'] == 'image') {
        final bytes = await _db.storage.from('stories').download(story['media_path'] as String);
        await Share.shareXFiles([XFile.fromData(bytes, mimeType: 'image/jpeg', name: 'story.jpg')], text: 'TextGen');
      } else {
        await Share.share(StoryRepo.url(story['media_path'] as String));
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'failed'))));
    }
    _resume();
  }

  Future<void> _waitImage(String url) async {
    try {
      final stream = NetworkImage(url).resolve(const ImageConfiguration());
      final c = Completer<void>();
      late ImageStreamListener l;
      l = ImageStreamListener((_, __) {
        c.complete();
        stream.removeListener(l);
      }, onError: (_, __) {
        c.complete();
        stream.removeListener(l);
      });
      stream.addListener(l);
      await c.future.timeout(const Duration(seconds: 10), onTimeout: () {});
    } catch (_) {}
  }

  Future<void> _startCurrent() async {
    final my = ++_token;
    _c.stop();
    final old = _video;
    _video = null;
    old?.dispose();
    _shownAt = DateTime.now();
    final story = _g.stories[_si];
    if (!_mine) {
      StoryRepo.seen.add(story['id'] as String);
      _db.from('story_views').upsert({'story_id': story['id'], 'viewer_id': _me},
          onConflict: 'story_id,viewer_id').then((_) {}, onError: (_) {});
    }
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
      if (mounted) setState(() {});
      // the clock only starts once the picture is really on screen
      await _waitImage(StoryRepo.url(story['media_path'] as String));
      if (my != _token || !mounted) return;
      _c.duration = Duration(seconds: (story['duration_s'] as num?)?.toInt() ?? 5);
      _shownAt = DateTime.now();
      if (!_focus.hasFocus) _c.forward(from: 0);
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
    if (_focus.hasFocus) return;
    if (_c.duration != null && _c.value < 1) _c.forward();
    _video?.play();
  }

  Future<void> _toggleLike() async {
    final id = _g.stories[_si]['id'] as String;
    HapticFeedback.mediumImpact();
    try {
      if (_liked.contains(id)) {
        setState(() => _liked.remove(id));
        await _db.from('story_likes').delete().eq('story_id', id).eq('user_id', _me);
      } else {
        setState(() {
          _liked.add(id);
          _reactEmoji = '❤️';
          _heart = true;
        });
        Future.delayed(const Duration(milliseconds: 700), () {
          if (mounted) setState(() => _heart = false);
        });
        await _db.from('story_likes').upsert({'story_id': id, 'user_id': _me, 'emoji': '❤️'}, onConflict: 'story_id,user_id');
      }
    } catch (_) {}
  }

  Future<void> _sendReply() async {
    final text = _reply.text.trim();
    if (text.isEmpty) return;
    _reply.clear();
    _focus.unfocus();
    try {
      await sendDm(_g.userId, '📖 ${t(context, 'sReplied')}: $text');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'sSent'))));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'failed'))));
    }
  }

  Future<void> _share() async {
    _pause();
    final story = _g.stories[_si];
    final chats = await ChatListRepo.load().catchError((_) => <ChatPreview>[]);
    if (!mounted) return;
    final pick = await showModalBottomSheet<ChatPreview>(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text(t(context, 'sShare'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          for (final c in chats)
            ListTile(
              leading: Avatar(url: c.info.avatar(_me), name: c.info.title(_me), radius: 20, group: c.info.isGroup),
              title: Text(c.info.title(_me)),
              onTap: () => Navigator.pop(ctx, c),
            ),
        ]),
      ),
    );
    if (pick != null) {
      try {
        final who = Nick.of(_g.user);
        if (story['media_type'] == 'image') {
          final bytes = await _db.storage.from('stories').download(story['media_path'] as String);
          final path = '${pick.info.id}/${DateTime.now().microsecondsSinceEpoch}.jpg';
          await Media.upload('chat-media', path, bytes, 'image/jpeg');
          await sendToConversation(pick.info.id, '📷 Photo', kind: 'image', extra: {'media_url': path});
        } else {
          await sendToConversation(pick.info.id, '🎬 ${t(context, 'sVideoFrom')} $who');
        }
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'sSent'))));
      } catch (_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'failed'))));
      }
    }
    _resume();
  }

  Future<void> _showViewers() async {
    _pause();
    final id = _g.stories[_si]['id'] as String;
    List<Map<String, dynamic>> views = [], likes = [];
    try {
      views = List<Map<String, dynamic>>.from(
          await _db.from('story_views').select('viewer_id, profiles!story_views_viewer_id_fkey(*)').eq('story_id', id));
      likes = List<Map<String, dynamic>>.from(await _db.from('story_likes').select('user_id, emoji').eq('story_id', id));
    } catch (_) {}
    if (!mounted) return;
    final likedBy = {for (final l in likes) l['user_id'] as String: l['emoji'] as String};
    await showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text('👁 ${views.length}   ❤️ ${likes.length}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          if (views.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(t(context, 'sNoViews'), style: TextStyle(color: HC.dim))),
          for (final v in views)
            Builder(builder: (_) {
              final p = Map<String, dynamic>.from((v['profiles'] ?? {}) as Map);
              return ListTile(
                leading: Avatar(url: p['avatar_url'] as String?, name: (p['display_name'] as String?) ?? '?', radius: 20),
                title: Text(Nick.of(p)),
                trailing: Text(likedBy[v['viewer_id']] ?? '', style: const TextStyle(fontSize: 22)),
              );
            }),
        ]),
      ),
    );
    _resume();
  }

  Widget _media(Map<String, dynamic> story) {
    if (story['media_type'] == 'video') {
      final v = _video;
      if (v == null || !v.value.isInitialized) {
        return Center(child: CircularProgressIndicator(color: HC.cyan));
      }
      return Center(child: AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v)));
    }
    return Image.network(
      StoryRepo.url(story['media_path'] as String),
      fit: BoxFit.contain,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, __, ___) => Center(child: Icon(Icons.broken_image, color: HC.dim, size: 48)),
      loadingBuilder: (c, child, p) => p == null ? child : Center(child: CircularProgressIndicator(color: HC.cyan)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final story = _g.stories[_si];
    final created = DateTime.parse(story['created_at'] as String).toLocal();
    final liked = _liked.contains(story['id']);
    return Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: true,
      body: Stack(children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              if (_focus.hasFocus) {
                _focus.unfocus();
                return;
              }
              // ignore the finger that opened the story
              if (DateTime.now().difference(_shownAt).inMilliseconds < 350) return;
              if (d.globalPosition.dx < MediaQuery.of(context).size.width / 3) {
                _prev();
              } else {
                _next();
              }
            },
            onLongPressStart: (_) => _pause(),
            onLongPressEnd: (_) => _resume(),
            child: _media(story),
          ),
        ),
        if (_heart)
          IgnorePointer(
            child: Center(child: Text(_reactEmoji, style: const TextStyle(fontSize: 110))),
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
              title: Text(_mine ? t(context, 'yourStory') : Nick.of(_g.user),
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              subtitle: Text(DateFormat.jm().format(created), style: const TextStyle(color: Colors.white70)),
              trailing: _mine
                  ? IconButton(icon: const Icon(Icons.delete_outline, color: Colors.white), onPressed: _deleteCurrent)
                  : IconButton(icon: const Icon(Icons.close, color: Colors.white), onPressed: () => Navigator.pop(context)),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              color: const Color(0x88000000),
              child: _mine
                  ? Row(children: [
                      TextButton.icon(
                        onPressed: _showViewers,
                        icon: const Icon(Icons.visibility_outlined, color: Colors.white),
                        label: Text(t(context, 'sViews'), style: const TextStyle(color: Colors.white)),
                      ),
                      TextButton.icon(
                        onPressed: _comments,
                        icon: const Icon(Icons.mode_comment_outlined, color: Colors.white),
                        label: Text(t(context, 'sComments'), style: const TextStyle(color: Colors.white)),
                      ),
                      const Spacer(),
                      IconButton(icon: const Icon(Icons.ios_share, color: Colors.white), onPressed: _shareOut),
                    ])
                  : Row(children: [
                      Expanded(
                        child: TextField(
                          controller: _reply,
                          focusNode: _focus,
                          style: const TextStyle(color: Colors.white),
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _sendReply(),
                          decoration: InputDecoration(
                            hintText: t(context, 'sReplyHint'),
                            hintStyle: const TextStyle(color: Colors.white54),
                            filled: true,
                            fillColor: const Color(0x33FFFFFF),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
                      GestureDetector(
                        onLongPress: _pickReaction,
                        child: IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: liked && _reactEmoji != '❤️'
                              ? Text(_reactEmoji, style: const TextStyle(fontSize: 22))
                              : Icon(liked ? Icons.favorite : Icons.favorite_border,
                                  color: liked ? Colors.redAccent : Colors.white),
                          onPressed: _toggleLike,
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.mode_comment_outlined, color: Colors.white),
                        onPressed: _comments,
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(_favs.contains(story['id']) ? Icons.star : Icons.star_border,
                            color: _favs.contains(story['id']) ? Colors.amberAccent : Colors.white),
                        onPressed: _toggleFav,
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.ios_share, color: Colors.white),
                        onPressed: _shareOut,
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.send_outlined, color: Colors.white),
                        onPressed: _share,
                      ),
                    ]),
            ),
          ]),
        ),
      ]),
    );
  }
}
