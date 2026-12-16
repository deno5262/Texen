import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../l10n.dart';
import '../widgets/hud.dart';

class _Stroke {
  final Color color;
  final double width; // fraction of image width
  final List<Offset> pts; // 0..1
  _Stroke(this.color, this.width) : pts = [];
}

class _Item {
  String text;
  Color color;
  Offset pos; // centre, 0..1
  double size; // fraction of image width
  String? font;
  bool bold = true;
  bool bg = false; // dark rounded box behind the text
  _Item(this.text, this.color, this.pos, this.size);
}

const _fonts = <String, String?>{
  'Sans': null,
  'Serif': 'serif',
  'Mono': 'monospace',
  'Script': 'cursive',
  'Casual': 'casual',
  'Narrow': 'sans-serif-condensed',
};

TextStyle _itemStyle(_Item it, double w) => TextStyle(
      color: it.color,
      fontSize: it.size * w,
      fontFamily: it.font,
      fontWeight: it.bold ? FontWeight.w700 : FontWeight.w400,
      shadows: it.bg ? null : const [Shadow(color: Color(0x99000000), blurRadius: 6)],
    );

enum _Mode { draw, text, crop }

const _palette = [
  Color(0xFFFFFFFF), Color(0xFF000000), Color(0xFFFF3B30), Color(0xFFFF9500), Color(0xFFFFD60A),
  Color(0xFF34C759), Color(0xFF4DD0FF), Color(0xFF0A84FF), Color(0xFFBF5AF2), Color(0xFFFF2D92),
];
const _emojis = ['😀', '😂', '😍', '🥰', '😎', '😭', '😡', '👍', '👎', '🙏', '❤️', '🔥', '✨', '🎉', '💯', '😘', '🤔', '😴', '🥳', '😱'];

/// Photo editor shown before a photo is sent: crop, draw, text, emoji. Pops with the edited JPEG bytes.
class ImageEditorScreen extends StatefulWidget {
  final Uint8List bytes;
  const ImageEditorScreen({super.key, required this.bytes});
  @override
  State<ImageEditorScreen> createState() => _ImageEditorScreenState();
}

class _ImageEditorScreenState extends State<ImageEditorScreen> {
  ui.Image? _base;
  final List<_Stroke> _strokes = [];
  final List<_Item> _items = [];
  _Mode _mode = _Mode.draw;
  Color _color = const Color(0xFFFF3B30);
  double _brush = 0.008;
  Rect _crop = const Rect.fromLTRB(0, 0, 1, 1);
  bool _busy = false;
  _Stroke? _live;
  _Item? _sel;

  @override
  void initState() {
    super.initState();
    _decode(widget.bytes);
  }

  Future<void> _decode(Uint8List b) async {
    final codec = await ui.instantiateImageCodec(b);
    final f = await codec.getNextFrame();
    if (mounted) setState(() => _base = f.image);
  }

  // ---- rendering the final picture at full resolution
  Future<ui.Image> _compose({double maxSide = 3000}) async {
    final base = _base!;
    var w = base.width.toDouble(), h = base.height.toDouble();
    final k = (w > h ? w : h) > maxSide ? maxSide / (w > h ? w : h) : 1.0;
    w *= k;
    h *= k;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawImageRect(base, Rect.fromLTWH(0, 0, base.width.toDouble(), base.height.toDouble()), Rect.fromLTWH(0, 0, w, h),
        Paint()..filterQuality = FilterQuality.high);
    for (final s in _strokes) {
      if (s.pts.isEmpty) continue;
      final p = Paint()
        ..color = s.color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = s.width * w;
      if (s.pts.length == 1) {
        c.drawCircle(Offset(s.pts[0].dx * w, s.pts[0].dy * h), s.width * w / 2, Paint()..color = s.color);
      } else {
        final path = Path()..moveTo(s.pts[0].dx * w, s.pts[0].dy * h);
        for (final q in s.pts.skip(1)) {
          path.lineTo(q.dx * w, q.dy * h);
        }
        c.drawPath(path, p);
      }
    }
    for (final it in _items) {
      final tp = TextPainter(
        text: TextSpan(text: it.text, style: _itemStyle(it, w)),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout(maxWidth: w * 0.95);
      final off = Offset(it.pos.dx * w - tp.width / 2, it.pos.dy * h - tp.height / 2);
      if (it.bg) {
        final pad = it.size * w * 0.25;
        c.drawRRect(
            RRect.fromRectAndRadius(Rect.fromLTWH(off.dx - pad, off.dy - pad / 2, tp.width + pad * 2, tp.height + pad), Radius.circular(pad)),
            Paint()..color = const Color(0xB3000000));
      }
      tp.paint(c, off);
    }
    return rec.endRecording().toImage(w.round(), h.round());
  }

  Future<void> _applyCrop() async {
    if (_base == null) return;
    setState(() => _busy = true);
    final full = await _compose(maxSide: 6000);
    final r = Rect.fromLTRB(_crop.left * full.width, _crop.top * full.height, _crop.right * full.width, _crop.bottom * full.height);
    final rec = ui.PictureRecorder();
    Canvas(rec).drawImageRect(full, r, Rect.fromLTWH(0, 0, r.width, r.height), Paint()..filterQuality = FilterQuality.high);
    final out = await rec.endRecording().toImage(r.width.round().clamp(1, 100000), r.height.round().clamp(1, 100000));
    if (!mounted) return;
    setState(() {
      _base = out;
      _strokes.clear();
      _items.clear();
      _crop = const Rect.fromLTRB(0, 0, 1, 1);
      _mode = _Mode.draw;
      _busy = false;
    });
  }

  Future<void> _rotate() async {
    if (_base == null) return;
    setState(() => _busy = true);
    final full = await _compose(maxSide: 6000);
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.translate(full.height.toDouble(), 0);
    c.rotate(math.pi / 2);
    c.drawImage(full, Offset.zero, Paint()..filterQuality = FilterQuality.high);
    final out = await rec.endRecording().toImage(full.height, full.width);
    if (!mounted) return;
    setState(() {
      _base = out;
      _strokes.clear();
      _items.clear();
      _sel = null;
      _crop = const Rect.fromLTRB(0, 0, 1, 1);
      _busy = false;
    });
  }

  Future<void> _done() async {
    if (_base == null) return;
    setState(() => _busy = true);
    try {
      final im = await _compose();
      final data = await im.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = data!.buffer.asUint8List();
      final jpg = img.encodeJpg(
          img.Image.fromBytes(width: im.width, height: im.height, bytes: rgba.buffer, numChannels: 4),
          quality: 92);
      if (mounted) Navigator.pop(context, Uint8List.fromList(jpg));
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'edFail'))));
      }
    }
  }

  Future<void> _addText({String initial = ''}) async {
    final ctl = TextEditingController(text: initial);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        content: TextField(controller: ctl, autofocus: true, maxLines: 3, minLines: 1, decoration: InputDecoration(hintText: t(ctx, 'edTextHint'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t(ctx, 'cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(t(ctx, 'ok'))),
        ],
      ),
    );
    if (v == null || v.isEmpty) return;
    setState(() {
      final it = _Item(v, _color, const Offset(0.5, 0.5), 0.07);
      _items.add(it);
      _sel = it;
    });
  }

  Future<void> _addTextEdit(_Item it) async {
    final ctl = TextEditingController(text: it.text);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: HC.panel,
        content: TextField(controller: ctl, autofocus: true, maxLines: 3, minLines: 1),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t(ctx, 'cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(t(ctx, 'ok'))),
        ],
      ),
    );
    if (v != null && v.isNotEmpty) setState(() => it.text = v);
  }

  void _addEmoji() {
    showModalBottomSheet(
      context: context,
      backgroundColor: HC.panel,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in _emojis)
              GestureDetector(
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() {
                    final it = _Item(e, Colors.white, const Offset(0.5, 0.5), 0.16)..bold = false;
                    _items.add(it);
                    _sel = it;
                  });
                },
                child: Padding(padding: const EdgeInsets.all(6), child: Text(e, style: const TextStyle(fontSize: 32))),
              ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final base = _base;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
        actions: [
          IconButton(
            icon: const Icon(Icons.undo),
            onPressed: () => setState(() {
              if (_items.isNotEmpty && (_strokes.isEmpty || _mode == _Mode.text)) {
                _items.removeLast();
              } else if (_strokes.isNotEmpty) {
                _strokes.removeLast();
              }
            }),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: HC.cyan, foregroundColor: HC.onCyan),
              onPressed: _busy ? null : (_mode == _Mode.crop ? _applyCrop : _done),
              child: Text(_mode == _Mode.crop ? t(context, 'edApply') : t(context, 'edSend')),
            ),
          ),
        ],
      ),
      body: base == null
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              Expanded(
                child: LayoutBuilder(builder: (ctx, box) {
                  final ar = base.width / base.height;
                  var w = box.maxWidth, h = w / ar;
                  if (h > box.maxHeight) {
                    h = box.maxHeight;
                    w = h * ar;
                  }
                  return Center(child: SizedBox(width: w, height: h, child: _stage(base, w, h)));
                }),
              ),
              if (_busy) const LinearProgressIndicator(),
              _toolbar(),
            ]),
    );
  }

  Widget _stage(ui.Image base, double w, double h) {
    return Stack(clipBehavior: Clip.none, children: [
      Positioned.fill(child: RawImage(image: base, fit: BoxFit.fill)),
      // strokes
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: _mode == _Mode.draw
              ? (d) {
                  final s = _Stroke(_color, _brush)..pts.add(Offset(d.localPosition.dx / w, d.localPosition.dy / h));
                  setState(() {
                    _live = s;
                    _strokes.add(s);
                  });
                }
              : null,
          onPanUpdate: _mode == _Mode.draw
              ? (d) => setState(() => _live?.pts.add(Offset((d.localPosition.dx / w).clamp(0, 1), (d.localPosition.dy / h).clamp(0, 1))))
              : null,
          onPanEnd: _mode == _Mode.draw ? (_) => _live = null : null,
          child: CustomPaint(painter: _StrokePainter(_strokes)),
        ),
      ),
      // text + emoji (drag to move, tap to edit text, long-press to delete)
      for (final it in _items)
        Positioned(
          left: it.pos.dx * w,
          top: it.pos.dy * h,
          child: FractionalTranslation(
            translation: const Offset(-0.5, -0.5),
            child: GestureDetector(
              onTap: () => setState(() => _sel = it),
              onDoubleTap: () => _addTextEdit(it),
              onPanStart: (_) => setState(() => _sel = it),
              onPanUpdate: (d) => setState(() => it.pos = Offset(
                  (it.pos.dx + d.delta.dx / w).clamp(0.0, 1.0), (it.pos.dy + d.delta.dy / h).clamp(0.0, 1.0))),
              onLongPress: () => setState(() {
                _items.remove(it);
                if (_sel == it) _sel = null;
              }),
              child: Container(
                constraints: BoxConstraints(maxWidth: w * 0.95),
                padding: it.bg ? EdgeInsets.all(it.size * w * 0.25) : EdgeInsets.zero,
                decoration: BoxDecoration(
                  color: it.bg ? const Color(0xB3000000) : null,
                  borderRadius: BorderRadius.circular(it.size * w * 0.25),
                  border: _sel == it ? Border.all(color: HC.cyan, width: 1.5) : null,
                ),
                child: Text(it.text, textAlign: TextAlign.center, style: _itemStyle(it, w)),
              ),
            ),
          ),
        ),
      if (_mode == _Mode.crop) _CropOverlay(rect: _crop, w: w, h: h, onChanged: (r) => setState(() => _crop = r)),
    ]);
  }

  Widget _toolbar() {
    Widget tab(IconData i, String label, _Mode m) => Expanded(
          child: InkWell(
            onTap: () {
              setState(() => _mode = m);
              if (m == _Mode.text) _addText();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(i, color: _mode == m ? HC.cyan : Colors.white70),
                Text(label, style: TextStyle(fontSize: 11, color: _mode == m ? HC.cyan : Colors.white70)),
              ]),
            ),
          ),
        );
    return Container(
      color: const Color(0xFF111111),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (_mode != _Mode.crop)
            SizedBox(
              height: 44,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
                for (final c in _palette)
                  GestureDetector(
                    onTap: () => setState(() {
                      _color = c;
                      if (_sel != null) _sel!.color = c;
                    }),
                    child: Container(
                      width: 30,
                      height: 30,
                      margin: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(color: _color == c ? HC.cyan : Colors.white38, width: _color == c ? 3 : 1),
                      ),
                    ),
                  ),
              ]),
            ),
          if (_mode == _Mode.text && _sel != null && _items.contains(_sel))
            SizedBox(
              height: 44,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
                for (final e in _fonts.entries)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
                    child: ChoiceChip(
                      label: Text(e.key, style: TextStyle(fontFamily: e.value)),
                      selected: _sel!.font == e.value,
                      onSelected: (_) => setState(() => _sel!.font = e.value),
                    ),
                  ),
                IconButton(
                  icon: Icon(Icons.format_bold, color: _sel!.bold ? HC.cyan : Colors.white70),
                  onPressed: () => setState(() => _sel!.bold = !_sel!.bold),
                ),
                IconButton(
                  icon: Icon(Icons.format_color_fill, color: _sel!.bg ? HC.cyan : Colors.white70),
                  onPressed: () => setState(() => _sel!.bg = !_sel!.bg),
                ),
              ]),
            ),
          if (_mode == _Mode.text && _sel != null && _items.contains(_sel))
            Slider(
              value: _sel!.size.clamp(0.03, 0.3),
              min: 0.03,
              max: 0.3,
              activeColor: HC.cyan,
              onChanged: (v) => setState(() => _sel!.size = v),
            ),
          if (_mode == _Mode.crop)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextButton.icon(
                onPressed: _busy ? null : _rotate,
                icon: const Icon(Icons.rotate_90_degrees_cw, color: Colors.white70),
                label: Text(t(context, 'edRotate'), style: const TextStyle(color: Colors.white70)),
              ),
            ),
          if (_mode == _Mode.draw)
            Slider(
              value: _brush,
              min: 0.003,
              max: 0.03,
              activeColor: HC.cyan,
              onChanged: (v) => setState(() => _brush = v),
            ),
          Row(children: [
            tab(Icons.brush, t(context, 'edDraw'), _Mode.draw),
            tab(Icons.title, t(context, 'edText'), _Mode.text),
            Expanded(
              child: InkWell(
                onTap: _addEmoji,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.emoji_emotions_outlined, color: Colors.white70),
                    Text(t(context, 'edEmoji'), style: const TextStyle(fontSize: 11, color: Colors.white70)),
                  ]),
                ),
              ),
            ),
            tab(Icons.crop, t(context, 'edCrop'), _Mode.crop),
          ]),
        ]),
      ),
    );
  }
}

class _StrokePainter extends CustomPainter {
  final List<_Stroke> strokes;
  _StrokePainter(this.strokes);
  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      if (s.pts.isEmpty) continue;
      final p = Paint()
        ..color = s.color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = s.width * size.width;
      if (s.pts.length == 1) {
        canvas.drawCircle(Offset(s.pts[0].dx * size.width, s.pts[0].dy * size.height), s.width * size.width / 2, Paint()..color = s.color);
        continue;
      }
      final path = Path()..moveTo(s.pts[0].dx * size.width, s.pts[0].dy * size.height);
      for (final q in s.pts.skip(1)) {
        path.lineTo(q.dx * size.width, q.dy * size.height);
      }
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

/// Crop frame with four draggable corners. [rect] is in 0..1 of the picture.
class _CropOverlay extends StatelessWidget {
  final Rect rect;
  final double w, h;
  final ValueChanged<Rect> onChanged;
  const _CropOverlay({required this.rect, required this.w, required this.h, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    const minSide = 0.12;
    Widget handle(double x, double y, void Function(Offset d) move) => Positioned(
          left: x * w - 22,
          top: y * h - 22,
          child: GestureDetector(
            onPanUpdate: (d) => move(Offset(d.delta.dx / w, d.delta.dy / h)),
            child: Container(
              width: 44,
              height: 44,
              color: Colors.transparent,
              child: Center(child: Container(width: 16, height: 16, decoration: BoxDecoration(color: HC.cyan, shape: BoxShape.circle))),
            ),
          ),
        );
    double cl(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);
    return Positioned.fill(
      child: Stack(children: [
        IgnorePointer(child: CustomPaint(size: Size(w, h), painter: _DimPainter(rect))),
        handle(rect.left, rect.top, (d) => onChanged(Rect.fromLTRB(cl(rect.left + d.dx, 0, rect.right - minSide), cl(rect.top + d.dy, 0, rect.bottom - minSide), rect.right, rect.bottom))),
        handle(rect.right, rect.top, (d) => onChanged(Rect.fromLTRB(rect.left, cl(rect.top + d.dy, 0, rect.bottom - minSide), cl(rect.right + d.dx, rect.left + minSide, 1), rect.bottom))),
        handle(rect.left, rect.bottom, (d) => onChanged(Rect.fromLTRB(cl(rect.left + d.dx, 0, rect.right - minSide), rect.top, rect.right, cl(rect.bottom + d.dy, rect.top + minSide, 1)))),
        handle(rect.right, rect.bottom, (d) => onChanged(Rect.fromLTRB(rect.left, rect.top, cl(rect.right + d.dx, rect.left + minSide, 1), cl(rect.bottom + d.dy, rect.top + minSide, 1)))),
      ]),
    );
  }
}

class _DimPainter extends CustomPainter {
  final Rect r;
  _DimPainter(this.r);
  @override
  void paint(Canvas canvas, Size s) {
    final full = Offset.zero & s;
    final hole = Rect.fromLTRB(r.left * s.width, r.top * s.height, r.right * s.width, r.bottom * s.height);
    canvas.drawPath(
        Path.combine(PathOperation.difference, Path()..addRect(full), Path()..addRect(hole)), Paint()..color = const Color(0x99000000));
    canvas.drawRect(hole, Paint()..style = PaintingStyle.stroke..strokeWidth = 2..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _DimPainter old) => old.r != r;
}
