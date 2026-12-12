import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Keeps the profile pictures of the people you chat with on the phone, so a notification can show the
/// real picture at once, even with the app closed and a slow connection (no more letters instead of faces).
class AvatarCache {
  static const _max = 14;

  static String _k(String url) => 'av_${url.hashCode}';

  static Future<Uint8List?> get(String url) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final s = p.getString(_k(url));
      if (s != null && s.isNotEmpty) return base64Decode(s);
    } catch (_) {}
    return null;
  }

  static Future<Uint8List?> _download(String url, Duration timeout) async {
    try {
      final client = HttpClient()..connectionTimeout = timeout;
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close().timeout(timeout);
      if (res.statusCode != 200) return null;
      final b = await consolidateHttpClientResponseBytes(res);
      return b.isEmpty ? null : b;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _put(String url, Uint8List bytes) async {
    try {
      final p = await SharedPreferences.getInstance();
      final keys = List<String>.from(p.getStringList('av_keys') ?? []);
      final k = _k(url);
      keys.remove(k);
      keys.add(k);
      while (keys.length > _max) {
        await p.remove(keys.removeAt(0));
      }
      await p.setString(k, base64Encode(bytes));
      await p.setStringList('av_keys', keys);
    } catch (_) {}
  }

  /// From the phone if it is there, otherwise download (a few tries) and keep it.
  static Future<Uint8List?> load(String url) async {
    final have = await get(url);
    if (have != null) return have;
    for (var i = 0; i < 3; i++) {
      final b = await _download(url, Duration(seconds: 5 + i * 3));
      if (b != null) {
        await _put(url, b);
        return b;
      }
    }
    return null;
  }

  /// Called while the app is open: fetch the pictures that are not on the phone yet.
  static Future<void> warm(Iterable<String?> urls) async {
    for (final u in urls) {
      if (u == null || u.isEmpty) continue;
      if (await get(u) != null) continue;
      final b = await _download(u, const Duration(seconds: 8));
      if (b != null) await _put(u, b);
    }
  }
}
