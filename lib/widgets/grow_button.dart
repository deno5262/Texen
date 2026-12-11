import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/fx.dart';
import 'hud.dart';

/// Messenger-style emoji button: tap sends it normally; press and hold and it grows bigger and bigger.
/// Release to send it at that size. Hold too long and it bursts (with a pop) and nothing is sent.
class GrowEmojiButton extends StatefulWidget {
  final String emoji;
  final Widget child; // how the button looks while idle
  final void Function(double scale) onSend;
  final double baseSize;
  const GrowEmojiButton({
    super.key,
    required this.emoji,
    required this.child,
    required this.onSend,
    this.baseSize = 48,
  });

  @override
  State<GrowEmojiButton> createState() => _GrowEmojiButtonState();
}

class _GrowEmojiButtonState extends State<GrowEmojiButton> with TickerProviderStateMixin {
  static const double maxScale = 3.4;
  late final AnimationController _grow =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 6500));
  late final AnimationController _burst =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 420));
  OverlayEntry? _entry;
  Offset _center = Offset.zero;
  bool _bursted = false;
  bool _holding = false;
  bool _burstThisPress = false; // once it popped, letting go must NOT send
  double _lastTick = 0;

  @override
  void initState() {
    super.initState();
    _grow.addListener(() {
      // soft tick every 12 % of growth
      if (_grow.value - _lastTick >= 0.08) {
        _lastTick = _grow.value;
        HapticFeedback.selectionClick();
      }
      Fx.inflateRate(0.8 + 0.9 * _grow.value);
    });
    _grow.addStatusListener((s) {
      if (s == AnimationStatus.completed && _holding && !_bursted) _explode();
    });
  }

  @override
  void dispose() {
    Fx.inflateStop();
    _removeOverlay();
    _grow.dispose();
    _burst.dispose();
    super.dispose();
  }

  double get _scale => 1 + (maxScale - 1) * _grow.value; // steady, slow growth

  void _removeOverlay() {
    _entry?.remove();
    _entry = null;
  }

  void _showOverlay() {
    final box = context.findRenderObject() as RenderBox;
    _center = box.localToGlobal(box.size.center(Offset.zero));
    _entry = OverlayEntry(builder: (ctx) {
      final screen = MediaQuery.of(ctx).size;
      return IgnorePointer(
        child: AnimatedBuilder(
          animation: Listenable.merge([_grow, _burst]),
          builder: (_, __) {
            final base = widget.baseSize;
            final sc = _bursted ? maxScale : _scale;
            final size = base * sc;
            final b = _burst.value;
            final bScale = 1 + b * 0.9;
            final double opacity = _bursted ? (1 - b).clamp(0.0, 1.0).toDouble() : 1.0;
            var left = _center.dx - size / 2;
            left = left.clamp(4.0, (screen.width - size - 4).clamp(4.0, 10000.0)).toDouble();
            final top = (_center.dy + 24 - size * 1.25).clamp(24.0, screen.height).toDouble();
            return Stack(children: [
              Positioned(
                left: left,
                top: top,
                child: Opacity(
                  opacity: opacity,
                  child: Transform.scale(
                    scale: _bursted ? bScale : 1,
                    child: _bursted
                        ? Stack(alignment: Alignment.center, children: [
                            // expanding ring
                            Container(
                              width: size * (1 + b * 1.2),
                              height: size * (1 + b * 1.2),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(color: HC.cyan.withOpacity(1 - b), width: 4 * (1 - b) + 1),
                              ),
                            ),
                            Text(widget.emoji,
                                style: TextStyle(fontSize: size * 0.82, decoration: TextDecoration.none)),
                          ])
                        : SizedBox(
                            width: size,
                            height: size,
                            child: FittedBox(
                              child: Text(widget.emoji,
                                  style: const TextStyle(fontSize: 60, decoration: TextDecoration.none)),
                            ),
                          ),
                  ),
                ),
              ),
            ]);
          },
        ),
      );
    });
    Overlay.of(context, rootOverlay: true).insert(_entry!);
  }

  void _start() {
    _holding = true;
    _bursted = false;
    _burstThisPress = false;
    Fx.inflateStart();
    _lastTick = 0;
    _burst.value = 0;
    HapticFeedback.mediumImpact();
    _showOverlay();
    _grow.forward(from: 0);
  }

  void _explode() {
    _bursted = true;
    _burstThisPress = true;
    _grow.stop();
    Fx.inflateStop();
    Fx.pop();
    _burst.forward(from: 0).whenComplete(() {
      _removeOverlay();
      _bursted = false;
    });
  }

  void _end() {
    if (!_holding) return;
    _holding = false;
    Fx.inflateStop();
    if (_burstThisPress || _bursted) return; // it popped: nothing is sent
    final s = _scale;
    _grow.stop();
    _removeOverlay();
    widget.onSend(double.parse(s.toStringAsFixed(1)));
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onSend(1.0),
      onLongPressStart: (_) => _start(),
      onLongPressEnd: (_) => _end(),
      onLongPressCancel: () {
        if (_holding && !_bursted) {
          _holding = false;
          Fx.inflateStop();
          _grow.stop();
          _removeOverlay();
        }
      },
      child: widget.child,
    );
  }
}
