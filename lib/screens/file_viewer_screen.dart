import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';
import 'package:video_player/video_player.dart';

import '../l10n.dart';
import '../services/media_service.dart';
import '../widgets/hud.dart';
import 'attach_preview_screen.dart';

/// Opens a sent file inside the app: PDF pages, photo, video. Anything else (APK, ZIP…) only offers Download.
class FileViewerScreen extends StatefulWidget {
  final String path; // storage path in chat-files
  final String name;
  final int? size;
  const FileViewerScreen({super.key, required this.path, required this.name, this.size});
  @override
  State<FileViewerScreen> createState() => _FileViewerScreenState();
}

class _FileViewerScreenState extends State<FileViewerScreen> {
  String? _url;
  PdfController? _pdf;
  VideoPlayerController? _vc;
  bool _failed = false;

  String get _ext => fileExt(widget.name);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final url = await Media.signedIn('chat-files', widget.path);
      _url = url;
      if (_ext == 'pdf') {
        final c = HttpClient();
        final req = await c.getUrl(Uri.parse(url));
        final res = await req.close();
        final bytes = BytesBuilder();
        await for (final chunk in res) {
          bytes.add(chunk);
        }
        c.close();
        _pdf = PdfController(document: PdfDocument.openData(bytes.toBytes()));
      } else if (const {'mp4', 'mkv', 'mov', '3gp', 'webm', 'm4v'}.contains(_ext)) {
        final v = VideoPlayerController.networkUrl(Uri.parse(url));
        await v.initialize();
        v.addListener(() {
          if (mounted) setState(() {});
        });
        _vc = v;
      }
    } catch (_) {
      _failed = true;
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _pdf?.dispose();
    _vc?.dispose();
    super.dispose();
  }

  Future<void> _download() async {
    final url = _url ?? await Media.signedIn('chat-files', widget.path);
    final ok = await Media.download(url, widget.name);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, ok ? 'dlStarted' : 'dlFail'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_failed) {
      body = Center(child: Text(t(context, 'dlFail'), style: TextStyle(color: HC.dim)));
    } else if (_pdf != null) {
      body = PdfView(controller: _pdf!, scrollDirection: Axis.vertical);
    } else if (const {'jpg', 'jpeg', 'png', 'webp', 'gif'}.contains(_ext)) {
      body = _url == null
          ? const Center(child: CircularProgressIndicator())
          : Center(child: InteractiveViewer(child: Image.network(_url!)));
    } else if (_vc != null) {
      final v = _vc!;
      body = Column(children: [
        Expanded(
          child: GestureDetector(
            onTap: () => v.value.isPlaying ? v.pause() : v.play(),
            child: Stack(alignment: Alignment.center, children: [
              AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v)),
              if (!v.value.isPlaying) const Icon(Icons.play_circle_fill, size: 64, color: Colors.white70),
            ]),
          ),
        ),
        VideoProgressIndicator(v, allowScrubbing: true, colors: VideoProgressColors(playedColor: HC.cyan)),
        const SizedBox(height: 16),
      ]);
    } else if (_url == null && _ext == 'pdf') {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(_ext == 'apk' ? Icons.android : Icons.insert_drive_file_outlined, size: 84, color: HC.cyan),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(widget.name, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          ),
          Text('${fmtSize(widget.size)} · ${_ext.toUpperCase()}', style: TextStyle(color: HC.dim)),
          const SizedBox(height: 20),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: HC.cyan, foregroundColor: HC.onCyan),
            onPressed: _download,
            icon: const Icon(Icons.download),
            label: Text(t(context, 'dlDownload')),
          ),
        ]),
      );
    }
    return Scaffold(
      appBar: AppBar(
        backgroundColor: HC.bg,
        elevation: 0,
        title: Text(widget.name, style: const TextStyle(fontSize: 15), overflow: TextOverflow.ellipsis),
        actions: [IconButton(icon: const Icon(Icons.download), onPressed: _download)],
      ),
      body: body,
    );
  }
}
