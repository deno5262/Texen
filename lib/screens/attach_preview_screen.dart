import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../l10n.dart';
import '../services/media_service.dart';
import '../widgets/hud.dart';
import 'image_editor_screen.dart';

class AttachResult {
  final File file;
  final String name;
  final String caption;
  AttachResult(this.file, this.name, this.caption);
}

const _imgExt = {'jpg', 'jpeg', 'png', 'webp', 'gif'};
const _vidExt = {'mp4', 'mkv', 'mov', '3gp', 'webm', 'm4v'};

String fileExt(String name) => name.contains('.') ? name.split('.').last.toLowerCase() : '';

String fmtSize(int? b) {
  if (b == null) return '';
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
  return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
}

String fmtDur(Duration d) {
  final m = d.inMinutes, s = d.inSeconds % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// Shown after picking a file: preview, optional edit (photo) / trim (video), caption, then Send.
class AttachPreviewScreen extends StatefulWidget {
  final File file;
  final String name;
  const AttachPreviewScreen({super.key, required this.file, required this.name});
  @override
  State<AttachPreviewScreen> createState() => _AttachPreviewScreenState();
}

class _AttachPreviewScreenState extends State<AttachPreviewScreen> {
  late File _file = widget.file;
  late String _name = widget.name;
  final _caption = TextEditingController();
  VideoPlayerController? _vc;
  RangeValues _range = const RangeValues(0, 1);
  int _durMs = 0;
  bool _busy = false;
  int _imgRev = 0;

  String get _ext => fileExt(_name);
  bool get _isImage => _imgExt.contains(_ext);
  bool get _isVideo => _vidExt.contains(_ext);

  @override
  void initState() {
    super.initState();
    if (_isVideo) _initVideo();
  }

  Future<void> _initVideo() async {
    final c = VideoPlayerController.file(_file);
    try {
      await c.initialize();
      c.addListener(() {
        if (!mounted) return;
        final end = _range.end.round();
        if (c.value.isPlaying && c.value.position.inMilliseconds >= end) {
          c.pause();
          c.seekTo(Duration(milliseconds: _range.start.round()));
        }
        setState(() {});
      });
      _durMs = c.value.duration.inMilliseconds;
      _range = RangeValues(0, _durMs.toDouble());
      if (mounted) setState(() => _vc = c);
    } catch (_) {}
  }

  @override
  void dispose() {
    _vc?.dispose();
    _caption.dispose();
    super.dispose();
  }

  Future<void> _editPhoto() async {
    final bytes = await _file.readAsBytes();
    if (!mounted) return;
    final out = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => ImageEditorScreen(bytes: bytes)));
    if (out == null) return;
    final f = File('${Directory.systemTemp.path}/edit_${DateTime.now().millisecondsSinceEpoch}.jpg');
    await f.writeAsBytes(out);
    setState(() {
      _file = f;
      _name = '${_name.replaceAll(RegExp(r'\.[^.]*$'), '')}.jpg';
      _imgRev++;
    });
  }

  Future<void> _send() async {
    setState(() => _busy = true);
    var f = _file;
    var name = _name;
    final vc = _vc;
    if (_isVideo && vc != null && (_range.start > 500 || _range.end < _durMs - 500)) {
      final dst = '${Directory.systemTemp.path}/trim_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final ok = await Media.trimVideo(_file.path, dst, _range.start.round(), _range.end.round());
      if (ok) {
        f = File(dst);
        name = name.replaceAll(RegExp(r'\.[^.]*$'), '') + '.mp4';
      } else if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'prevTrimFail'))));
        return;
      }
    }
    if (mounted) Navigator.pop(context, AttachResult(f, name, _caption.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final vc = _vc;
    Widget body;
    if (_isImage) {
      body = Center(child: InteractiveViewer(child: Image.file(_file, key: ValueKey(_imgRev))));
    } else if (_isVideo) {
      body = vc == null
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              Expanded(
                child: GestureDetector(
                  onTap: () => setState(() {
                    if (vc.value.isPlaying) {
                      vc.pause();
                    } else {
                      if (vc.value.position.inMilliseconds >= _range.end.round() - 100) {
                        vc.seekTo(Duration(milliseconds: _range.start.round()));
                      }
                      vc.play();
                    }
                  }),
                  child: Stack(alignment: Alignment.center, children: [
                    AspectRatio(aspectRatio: vc.value.aspectRatio, child: VideoPlayer(vc)),
                    if (!vc.value.isPlaying) const Icon(Icons.play_circle_fill, size: 64, color: Colors.white70),
                  ]),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Column(children: [
                  RangeSlider(
                    values: _range,
                    min: 0,
                    max: _durMs.toDouble(),
                    activeColor: HC.cyan,
                    onChanged: (v) {
                      setState(() => _range = v);
                      vc.seekTo(Duration(milliseconds: v.start.round()));
                    },
                  ),
                  Text(
                      '${t(context, 'prevLength')}: ${fmtDur(Duration(milliseconds: (_range.end - _range.start).round()))}'
                      '   (${fmtDur(Duration(milliseconds: _range.start.round()))} – ${fmtDur(Duration(milliseconds: _range.end.round()))})',
                      style: TextStyle(color: HC.dim, fontSize: 12)),
                ]),
              ),
            ]);
    } else {
      body = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.insert_drive_file_outlined, size: 84, color: HC.cyan),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(_name, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 6),
          FutureBuilder<int>(
            future: _file.length(),
            builder: (_, s) => Text('${fmtSize(s.data)} · ${_ext.toUpperCase()}', style: TextStyle(color: HC.dim)),
          ),
        ]),
      );
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        title: Text(_name, style: const TextStyle(fontSize: 15), overflow: TextOverflow.ellipsis),
        actions: [
          if (_isImage) IconButton(icon: const Icon(Icons.edit), onPressed: _editPhoto),
        ],
      ),
      body: Column(children: [
        Expanded(child: body),
        Container(
          color: const Color(0xFF111111),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: SafeArea(
            top: false,
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _caption,
                  minLines: 1,
                  maxLines: 4,
                  decoration: InputDecoration(
                    hintText: t(context, 'prevCaption'),
                    filled: true,
                    fillColor: const Color(0xFF1E1E1E),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _busy
                  ? const SizedBox(width: 48, height: 48, child: Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2)))
                  : FloatingActionButton(
                      mini: false,
                      backgroundColor: HC.cyan,
                      foregroundColor: HC.onCyan,
                      onPressed: _send,
                      child: const Icon(Icons.send),
                    ),
            ]),
          ),
        ),
      ]),
    );
  }
}
