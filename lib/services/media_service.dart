import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';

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

  /// Upload a file with live progress (0..1). Returns false if cancelled via [cancel].
  static Future<bool> uploadFile(String bucket, String path, File file, String contentType,
      {required void Function(double) onProgress, UploadCancel? cancel}) async {
    final token = _db.auth.currentSession?.accessToken ?? AppConfig.supabaseAnonKey;
    final total = await file.length();
    final enc = path.split('/').map(Uri.encodeComponent).join('/');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    cancel?._client = client;
    try {
      final req = await client.postUrl(Uri.parse('${AppConfig.supabaseUrl}/storage/v1/object/$bucket/$enc'));
      req.headers.set('apikey', AppConfig.supabaseAnonKey);
      req.headers.set('Authorization', 'Bearer $token');
      req.headers.set('Content-Type', contentType);
      req.headers.set('x-upsert', 'false');
      req.contentLength = total;
      var sent = 0;
      await for (final chunk in file.openRead()) {
        if (cancel?.cancelled == true) throw const _Stop();
        req.add(chunk);
        sent += chunk.length;
        onProgress(sent / total);
        await req.flush();
      }
      final res = await req.close();
      final ok = res.statusCode >= 200 && res.statusCode < 300;
      await res.drain();
      if (!ok) throw HttpException('upload failed ${res.statusCode}');
      return true;
    } on _Stop {
      return false;
    } catch (e) {
      if (cancel?.cancelled == true) return false;
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  static const _ch = MethodChannel('textgen/shortcut');

  /// Saves a file into the phone's Downloads/TextGen folder (Android download manager, shows progress notification).
  static Future<bool> download(String url, String name) async {
    try {
      return (await _ch.invokeMethod<bool>('download', {'url': url, 'name': name})) == true;
    } catch (_) {
      return false;
    }
  }

  /// Cuts a video file without re-encoding. Returns true when [dst] was written.
  static Future<bool> trimVideo(String src, String dst, int startMs, int endMs) async {
    try {
      return (await _ch.invokeMethod<bool>('trimVideo', {'src': src, 'dst': dst, 'startMs': startMs, 'endMs': endMs})) == true;
    } catch (_) {
      return false;
    }
  }
}

class _Stop implements Exception {
  const _Stop();
}

class UploadCancel {
  bool cancelled = false;
  HttpClient? _client;
  void cancel() {
    cancelled = true;
    try {
      _client?.close(force: true);
    } catch (_) {}
  }
}

