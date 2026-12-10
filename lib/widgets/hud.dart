import 'package:flutter/material.dart';

import '../l10n.dart';
import '../services/fx.dart';

/// TextGen "HUD" look: dark navy, cyan accents, cut-corner panels, faint grid.
class HC {
  static const bg = Color(0xFF050A14);
  static const panel = Color(0xFF0C1626);
  static const panel2 = Color(0xFF0A1220);
  static const border = Color(0xFF1E3A5F);
  static const cyan = Color(0xFF4DD0FF);
  static const onCyan = Color(0xFF021018);
  static const text = Color(0xFFE6F1FF);
  static const dim = Color(0xFF7F93AD);
  static const green = Color(0xFF3DDC84);
  static const red = Color(0xFFFF5C7A);
}

ThemeData hudTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: Colors.transparent,
    colorScheme: const ColorScheme.dark(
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
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF07101E), HC.bg],
        ),
      ),
      child: CustomPaint(painter: _GridPainter(), child: child),
    );
  }
}

class _GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x124DD0FF)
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
        shape: const BeveledRectangleBorder(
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
                ? const SizedBox(
                    height: 22,
                    width: 22,
                    child: CircularProgressIndicator(strokeWidth: 2, color: HC.onCyan))
                : Text(label,
                    style: const TextStyle(color: HC.onCyan, fontWeight: FontWeight.bold, fontSize: 16)),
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
      keyboardType: widget.keyboardType,
      textCapitalization: widget.capitalization,
      minLines: widget.obscure ? 1 : widget.minLines,
      maxLines: widget.obscure ? 1 : widget.maxLines,
      cursorColor: HC.cyan,
      style: const TextStyle(color: HC.text, fontSize: 16),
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
        hintStyle: const TextStyle(color: HC.dim),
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
