import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../services/fx.dart';

/// One colour set. Two are built in: the cyan sci-fi HUD and the purple "Neon Love" look.
class HudPalette {
  final String id;
  final Color bg, panel, panel2, border, accent, onAccent, text, dim, green, red, bgTop;
  final bool love;
  const HudPalette({
    required this.id,
    required this.bg,
    required this.bgTop,
    required this.panel,
    required this.panel2,
    required this.border,
    required this.accent,
    required this.onAccent,
    required this.text,
    required this.dim,
    required this.green,
    required this.red,
    this.love = false,
  });

  static const cyan = HudPalette(
    id: 'cyan',
    bg: Color(0xFF050A14),
    bgTop: Color(0xFF07101E),
    panel: Color(0xFF0C1626),
    panel2: Color(0xFF0A1220),
    border: Color(0xFF1E3A5F),
    accent: Color(0xFF4DD0FF),
    onAccent: Color(0xFF021018),
    text: Color(0xFFE6F1FF),
    dim: Color(0xFF7F93AD),
    green: Color(0xFF3DDC84),
    red: Color(0xFFFF5C7A),
  );

  static const love_ = HudPalette(
    id: 'love',
    bg: Color(0xFF07010F),
    bgTop: Color(0xFF1A0636),
    panel: Color(0xFF16082B),
    panel2: Color(0xFF11061F),
    border: Color(0xFF5B24A0),
    accent: Color(0xFFC77DFF),
    onAccent: Color(0xFF14031F),
    text: Color(0xFFF6EDFF),
    dim: Color(0xFFA68CC8),
    green: Color(0xFF4BE3A0),
    red: Color(0xFFFF5C9A),
    love: true,
  );

  static HudPalette byId(String? id) => id == 'love' ? love_ : cyan;
}

/// TextGen look. Colours come from the active palette, so the theme can change at runtime.
class HC {
  static HudPalette p = HudPalette.cyan;
  static final ValueNotifier<String> themeId = ValueNotifier('cyan');

  static Color get bg => p.bg;
  static Color get panel => p.panel;
  static Color get panel2 => p.panel2;
  static Color get border => p.border;
  static Color get cyan => p.accent;
  static Color get onCyan => p.onAccent;
  static Color get text => p.text;
  static Color get dim => p.dim;
  static Color get green => p.green;
  static Color get red => p.red;

  static Future<void> loadTheme() async {
    try {
      final sp = await SharedPreferences.getInstance();
      p = HudPalette.byId(sp.getString('theme'));
      themeId.value = p.id;
    } catch (_) {}
  }

  static Future<void> setTheme(String id) async {
    p = HudPalette.byId(id);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString('theme', p.id);
    } catch (_) {}
    themeId.value = p.id; // the whole app is rebuilt with the new colours
  }
}

ThemeData hudTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: Colors.transparent,
    colorScheme: ColorScheme.dark(
      primary: HC.cyan,
      onPrimary: HC.onCyan,
      secondary: HC.cyan,
      surface: HC.panel,
      onSurface: HC.text,
      error: HC.red,
    ),
    textTheme: base.textTheme.apply(bodyColor: HC.text, displayColor: HC.text),
  );
}

const _cut = BeveledRectangleBorder(
  borderRadius: BorderRadius.only(topLeft: Radius.circular(14), bottomRight: Radius.circular(14)),
);

class HudBackground extends StatelessWidget {
  final Widget child;
  const HudBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [HC.p.bgTop, HC.bg],
        ),
      ),
      child: CustomPaint(
        painter: HC.p.love ? _LovePainter() : _GridPainter(HC.cyan.withOpacity(0.07)),
        child: child,
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  final Color color;
  _GridPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (double x = 0; x < size.width; x += 40) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
    }
    for (double y = 0; y < size.height; y += 40) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// "Neon Love": glowing hearts, butterflies, sparkles and a moon on deep violet.
class _LovePainter extends CustomPainter {
  Path _heart(Offset c, double s) {
    final path = Path();
    path.moveTo(c.dx, c.dy + s * 0.9);
    path.cubicTo(c.dx - s * 1.6, c.dy - s * 0.2, c.dx - s * 0.7, c.dy - s * 1.5, c.dx, c.dy - s * 0.55);
    path.cubicTo(c.dx + s * 0.7, c.dy - s * 1.5, c.dx + s * 1.6, c.dy - s * 0.2, c.dx, c.dy + s * 0.9);
    return path;
  }

  Path _wing(Offset c, double s, double dir, double rot) {
    final path = Path();
    path.moveTo(c.dx, c.dy);
    path.cubicTo(c.dx + dir * s * 1.5, c.dy - s * 1.6, c.dx + dir * s * 2.1, c.dy - s * 0.1, c.dx, c.dy);
    path.moveTo(c.dx, c.dy);
    path.cubicTo(c.dx + dir * s * 1.2, c.dy + s * 0.2, c.dx + dir * s * 1.5, c.dy + s * 1.3, c.dx, c.dy);
    return path;
  }

  Path _sparkle(Offset c, double s) {
    final path = Path();
    path.moveTo(c.dx, c.dy - s);
    path.quadraticBezierTo(c.dx, c.dy, c.dx + s, c.dy);
    path.quadraticBezierTo(c.dx, c.dy, c.dx, c.dy + s);
    path.quadraticBezierTo(c.dx, c.dy, c.dx - s, c.dy);
    path.quadraticBezierTo(c.dx, c.dy, c.dx, c.dy - s);
    return path;
  }

  void _neon(Canvas canvas, Path path, Color color, {double w = 1.6, bool fill = false}) {
    final glow = Paint()
      ..style = fill ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = w * 3.2
      ..color = color.withOpacity(0.35)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
    canvas.drawPath(path, glow);
    final core = Paint()
      ..style = fill ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round
      ..color = color.withOpacity(fill ? 0.75 : 0.85);
    canvas.drawPath(path, core);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final violet = const Color(0xFFC77DFF);
    final pink = const Color(0xFFFF6FD8);
    final blue = const Color(0xFF8E8BFF);

    // glowing moon, top right
    final moonC = Offset(w * 0.86, h * 0.14);
    canvas.drawCircle(
      moonC,
      w * 0.16,
      Paint()
        ..color = violet.withOpacity(0.10)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 30),
    );
    _neon(canvas, Path()..addArc(Rect.fromCircle(center: moonC, radius: w * 0.09), 0.9, 4.3), violet, w: 1.4);

    // big heart outline, bottom left
    _neon(canvas, _heart(Offset(w * 0.22, h * 0.86), w * 0.2), pink, w: 2.0);
    _neon(canvas, _heart(Offset(w * 0.22, h * 0.86), w * 0.15), violet, w: 1.2);

    // small hearts
    final hearts = <List<double>>[
      [0.10, 0.20, 9], [0.90, 0.40, 11], [0.78, 0.72, 8], [0.50, 0.93, 7], [0.06, 0.55, 7], [0.62, 0.08, 6],
    ];
    for (var i = 0; i < hearts.length; i++) {
      _neon(canvas, _heart(Offset(w * hearts[i][0], h * hearts[i][1]), hearts[i][2]), i.isEven ? pink : violet, w: 1.3);
    }

    // butterflies
    final bf = <List<double>>[
      [0.12, 0.36, 9], [0.88, 0.58, 11], [0.70, 0.90, 8], [0.40, 0.12, 7],
    ];
    for (var i = 0; i < bf.length; i++) {
      final c = Offset(w * bf[i][0], h * bf[i][1]);
      final col = i.isEven ? violet : blue;
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(i.isEven ? -0.4 : 0.35);
      canvas.translate(-c.dx, -c.dy);
      _neon(canvas, _wing(c, bf[i][2], 1, 0), col, w: 1.3);
      _neon(canvas, _wing(c, bf[i][2], -1, 0), col, w: 1.3);
      canvas.restore();
    }

    // sparkles
    final rnd = math.Random(11);
    for (var i = 0; i < 16; i++) {
      final c = Offset(rnd.nextDouble() * w, rnd.nextDouble() * h);
      _neon(canvas, _sparkle(c, 3 + rnd.nextDouble() * 5), i % 3 == 0 ? pink : Colors.white, w: 1.0, fill: true);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class HudPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const HudPanel({super.key, required this.child, this.padding = const EdgeInsets.all(20)});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: ShapeDecoration(
        color: HC.panel.withOpacity(0.92),
        shape: BeveledRectangleBorder(
          borderRadius: BorderRadius.only(topLeft: Radius.circular(14), bottomRight: Radius.circular(14)),
          side: BorderSide(color: HC.border, width: 1.2),
        ),
      ),
      child: child,
    );
  }
}

class HudButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  const HudButton({super.key, required this.label, this.onPressed, this.busy = false});

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    return Material(
      color: enabled ? HC.cyan : HC.cyan.withOpacity(0.4),
      shape: _cut,
      child: InkWell(
        customBorder: _cut,
        onTap: enabled
            ? () {
                Fx.tap();
                onPressed!();
              }
            : null,
        child: SizedBox(
          height: 52,
          width: double.infinity,
          child: Center(
            child: busy
                ? SizedBox(
                    height: 22,
                    width: 22,
                    child: CircularProgressIndicator(strokeWidth: 2, color: HC.onCyan))
                : Text(label,
                    style: TextStyle(color: HC.onCyan, fontWeight: FontWeight.bold, fontSize: 16)),
          ),
        ),
      ),
    );
  }
}

/// Text field that vibrates and plays a mechanical click for every character typed.
class HudField extends StatefulWidget {
  final TextEditingController controller;
  final String hint;
  final bool obscure;
  final bool pill;
  final int minLines;
  final int maxLines;
  final TextInputType? keyboardType;
  final TextCapitalization capitalization;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffix;
  final Widget? prefix;
  final bool autofocus;
  final FocusNode? focusNode;

  const HudField({
    super.key,
    required this.controller,
    required this.hint,
    this.obscure = false,
    this.pill = false,
    this.minLines = 1,
    this.maxLines = 1,
    this.keyboardType,
    this.capitalization = TextCapitalization.none,
    this.onChanged,
    this.onSubmitted,
    this.suffix,
    this.prefix,
    this.autofocus = false,
    this.focusNode,
  });

  @override
  State<HudField> createState() => _HudFieldState();
}

class _HudFieldState extends State<HudField> {
  int _prev = 0;

  void _sync() {
    // programmatic clear (e.g. after sending) must not play a delete sound
    if (widget.controller.text.isEmpty) _prev = 0;
  }

  @override
  void initState() {
    super.initState();
    _prev = widget.controller.text.length;
    widget.controller.addListener(_sync);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(widget.pill ? 26 : 10);
    OutlineInputBorder border(Color c) =>
        OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: c, width: 1.2));
    return TextField(
      controller: widget.controller,
      obscureText: widget.obscure,
      autofocus: widget.autofocus,
      focusNode: widget.focusNode,
      keyboardType: widget.keyboardType,
      textCapitalization: widget.capitalization,
      minLines: widget.obscure ? 1 : widget.minLines,
      maxLines: widget.obscure ? 1 : widget.maxLines,
      cursorColor: HC.cyan,
      style: TextStyle(color: HC.text, fontSize: 16),
      onSubmitted: widget.onSubmitted,
      onChanged: (v) {
        if (v.length > _prev) {
          Fx.key();
        } else if (v.length < _prev) {
          Fx.back();
        }
        _prev = v.length;
        widget.onChanged?.call(v);
      },
      decoration: InputDecoration(
        hintText: widget.hint,
        hintStyle: TextStyle(color: HC.dim),
        filled: true,
        fillColor: HC.panel2,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: border(HC.border),
        enabledBorder: border(HC.border),
        focusedBorder: border(HC.cyan),
        suffixIcon: widget.suffix,
        prefixIcon: widget.prefix,
      ),
    );
  }
}

class Avatar extends StatelessWidget {
  final String? url;
  final String name;
  final double radius;
  final bool online;
  final bool group;
  const Avatar({super.key, this.url, required this.name, this.radius = 24, this.online = false, this.group = false});

  @override
  Widget build(BuildContext context) {
    final initial = name.isNotEmpty ? name.characters.first.toUpperCase() : '?';
    final circle = CircleAvatar(
      radius: radius,
      backgroundColor: HC.border,
      foregroundImage: (url != null && url!.isNotEmpty) ? NetworkImage(url!) : null,
      child: group
          ? Icon(Icons.groups, color: HC.cyan, size: radius * 1.0)
          : Text(initial, style: TextStyle(color: HC.cyan, fontWeight: FontWeight.bold, fontSize: radius * 0.8)),
    );
    if (!online) return circle;
    return Stack(children: [
      circle,
      Positioned(
        right: 0,
        bottom: 0,
        child: Container(
          width: radius * 0.6,
          height: radius * 0.6,
          decoration: BoxDecoration(
            color: HC.green,
            shape: BoxShape.circle,
            border: Border.all(color: HC.bg, width: 2),
          ),
        ),
      ),
    ]);
  }
}

/// Bangla / English pill switch.
class LangToggle extends StatelessWidget {
  const LangToggle({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: langNotifier,
      builder: (_, lang, __) {
        Widget item(String code, String label) {
          final on = lang == code;
          return GestureDetector(
            onTap: () {
              Fx.tap();
              setLang(code);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              decoration: BoxDecoration(
                color: on ? HC.cyan : Colors.transparent,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(label,
                  style: TextStyle(color: on ? HC.onCyan : HC.text, fontWeight: FontWeight.w600)),
            ),
          );
        }

        return Container(
          decoration: BoxDecoration(
            border: Border.all(color: HC.border),
            borderRadius: BorderRadius.circular(22),
            color: HC.panel2,
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [item('bn', 'বাংলা'), item('en', 'English')]),
        );
      },
    );
  }
}
