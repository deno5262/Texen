import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:photo_manager/photo_manager.dart';

import '../l10n.dart';
import '../widgets/hud.dart';

/// In-app gallery (like WhatsApp): all photos and videos in one grid, tabs All / Photos / Videos,
/// tap to select several (numbered), Send. Returns the original files.
class GalleryPickerScreen extends StatefulWidget {
  const GalleryPickerScreen({super.key});
  @override
  State<GalleryPickerScreen> createState() => _GalleryPickerScreenState();
}

class _GalleryPickerScreenState extends State<GalleryPickerScreen> {
  static const _max = 10;
  int _tab = 0; // 0 all, 1 photos, 2 videos
  bool _loading = true;
  bool _noAccess = false;
  AssetPathEntity? _path;
  final List<AssetEntity> _assets = [];
  final List<AssetEntity> _picked = [];
  int _page = 0;
  bool _more = true;
  bool _busy = false;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600) _loadMore();
    });
    _init();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      final ps = await PhotoManager.requestPermissionExtend();
      if (!ps.hasAccess) {
        if (mounted) setState(() {
              _noAccess = true;
              _loading = false;
            });
        return;
      }
      await _loadAlbum();
    } catch (_) {
      if (mounted) setState(() {
            _noAccess = true;
            _loading = false;
          });
    }
  }

  RequestType get _type => _tab == 1 ? RequestType.image : (_tab == 2 ? RequestType.video : RequestType.common);

  Future<void> _loadAlbum() async {
    setState(() {
      _loading = true;
      _assets.clear();
      _page = 0;
      _more = true;
    });
    final fog = FilterOptionGroup()..addOrderOption(OrderOption(type: OrderOptionType.createDate, asc: false));
    final paths = await PhotoManager.getAssetPathList(onlyAll: true, type: _type, filterOption: fog);
    _path = paths.isEmpty ? null : paths.first;
    await _loadMore();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadMore() async {
    if (_busy || !_more || _path == null) return;
    _busy = true;
    try {
      final list = await _path!.getAssetListPaged(page: _page, size: 120);
      _page++;
      if (list.length < 120) _more = false;
      if (mounted) {
        setState(() {
          _assets.addAll(list);
          _assets.sort((a, b) => b.createDateTime.compareTo(a.createDateTime)); // newest first
        });
      }
    } catch (_) {
      _more = false;
    }
    _busy = false;
  }

  void _toggle(AssetEntity a) {
    setState(() {
      final i = _picked.indexWhere((x) => x.id == a.id);
      if (i >= 0) {
        _picked.removeAt(i);
      } else if (_picked.length < _max) {
        _picked.add(a);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'gpMax'))));
      }
    });
  }

  Future<void> _done() async {
    final files = <File>[];
    for (final a in _picked) {
      final f = await a.originFile ?? await a.file;
      if (f != null) files.add(f);
    }
    if (mounted) Navigator.pop(context, files);
  }

  Future<void> _system() async {
    final list = await ImagePicker().pickMultipleMedia();
    if (!mounted) return;
    Navigator.pop(context, [for (final x in list) File(x.path)]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: HC.bg,
      appBar: AppBar(
        backgroundColor: HC.bg,
        elevation: 0,
        title: Text(_picked.isEmpty ? t(context, 'attGallery') : '${_picked.length} ${t(context, 'gpSelected')}'),
      ),
      body: _noAccess
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.photo_library_outlined, size: 56, color: HC.dim),
                  const SizedBox(height: 14),
                  Text(t(context, 'gpNoAccess'), textAlign: TextAlign.center, style: TextStyle(color: HC.dim)),
                  const SizedBox(height: 18),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: HC.cyan, foregroundColor: HC.onCyan),
                    onPressed: PhotoManager.openSetting,
                    child: Text(t(context, 'gpOpenSettings')),
                  ),
                  TextButton(onPressed: _system, child: Text(t(context, 'gpSystem'), style: TextStyle(color: HC.cyan))),
                ]),
              ),
            )
          : Column(children: [
              Row(children: [
                for (final e in [(0, 'gpAll'), (1, 'gpPhotos'), (2, 'gpVideos')])
                  Expanded(
                    child: InkWell(
                      onTap: () {
                        if (_tab == e.$1) return;
                        _tab = e.$1;
                        _loadAlbum();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: _tab == e.$1 ? HC.cyan : Colors.transparent, width: 2)),
                        ),
                        child: Center(
                          child: Text(t(context, e.$2),
                              style: TextStyle(color: _tab == e.$1 ? HC.cyan : HC.dim, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ),
                  ),
              ]),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _assets.isEmpty
                        ? Center(child: Text(t(context, 'gpEmpty'), style: TextStyle(color: HC.dim)))
                        : GridView.builder(
                            controller: _scroll,
                            padding: const EdgeInsets.all(2),
                            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
                            itemCount: _assets.length,
                            itemBuilder: (_, i) {
                              final a = _assets[i];
                              final n = _picked.indexWhere((x) => x.id == a.id);
                              return GestureDetector(
                                onTap: () => _toggle(a),
                                child: Stack(fit: StackFit.expand, children: [
                                  _Thumb(key: ValueKey(a.id), asset: a),
                                  if (a.type == AssetType.video)
                                    Positioned(
                                      left: 4,
                                      bottom: 4,
                                      child: Row(children: [
                                        const Icon(Icons.videocam, size: 16, color: Colors.white),
                                        const SizedBox(width: 3),
                                        Text(_dur(a.videoDuration),
                                            style: const TextStyle(color: Colors.white, fontSize: 12, shadows: [Shadow(blurRadius: 4)])),
                                      ]),
                                    ),
                                  if (n >= 0) Container(color: HC.cyan.withOpacity(0.28)),
                                  Positioned(
                                    right: 5,
                                    top: 5,
                                    child: Container(
                                      width: 24,
                                      height: 24,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: n >= 0 ? HC.cyan : Colors.black26,
                                        border: Border.all(color: Colors.white, width: 1.6),
                                      ),
                                      child: n >= 0
                                          ? Text('${n + 1}', style: TextStyle(color: HC.onCyan, fontSize: 12, fontWeight: FontWeight.bold))
                                          : null,
                                    ),
                                  ),
                                ]),
                              );
                            },
                          ),
              ),
              if (_picked.isNotEmpty)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                    child: SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: HC.cyan, foregroundColor: HC.onCyan),
                        onPressed: _done,
                        icon: const Icon(Icons.send),
                        label: Text('${t(context, 'send')} (${_picked.length})'),
                      ),
                    ),
                  ),
                ),
            ]),
    );
  }

  String _dur(Duration d) {
    final m = d.inMinutes, s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

class _Thumb extends StatefulWidget {
  final AssetEntity asset;
  const _Thumb({super.key, required this.asset});
  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  late final Future<Uint8List?> _f = widget.asset.thumbnailDataWithSize(const ThumbnailSize.square(260));
  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _f,
      builder: (_, s) {
        final d = s.data;
        if (d == null) return Container(color: HC.panel2);
        return Image.memory(d, fit: BoxFit.cover, gaplessPlayback: true);
      },
    );
  }
}
