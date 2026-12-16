import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Private chat media is stored by path; we sign short-lived URLs to show it.
class Media {
  static final _db = Supabase.instance.client;
  static final Map<String, String> _cache = {};

  static Future<String> signed(String path) async {
    final hit = _cache[path];
    if (hit != null) return hit;
    final url = await _db.storage.from('chat-media').createSignedUrl(path, 3600);
    _cache[path] = url;
    return url;
  }

  static Future<String> signedIn(String bucket, String path) async {
    final key = '$bucket/$path';
    final hit = _cache[key];
    if (hit != null) return hit;
    final url = await _db.storage.from(bucket).createSignedUrl(path, 3600);
    _cache[key] = url;
    return url;
  }

  static Future<void> upload(String bucket, String path, Uint8List bytes, String contentType,
      {bool upsert = false}) async {
    await _db.storage
        .from(bucket)
        .uploadBinary(path, bytes, fileOptions: FileOptions(contentType: contentType, upsert: upsert));
  }
}
