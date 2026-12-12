import 'package:flutter/widgets.dart';

import '../l10n.dart';

/// A short, human message for any error (never a wall of technical text).
String friendlyError(BuildContext context, Object e) {
  final s = e.toString().toLowerCase();
  final net = s.contains('socket') ||
      s.contains('host lookup') ||
      s.contains('network') ||
      s.contains('timeout') ||
      s.contains('timed out') ||
      s.contains('connection') ||
      s.contains('clientexception') ||
      s.contains('handshake');
  return t(context, net ? 'errNet' : 'errGeneric');
}
