/// Supabase project "TextGen". The anon key is public by design:
/// security comes from the Row Level Security rules in supabase/schema.sql.
class AppConfig {
  static const supabaseUrl = 'https://khzieygnvqkunloehiwe.supabase.co';
  static const supabaseAnonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImtoemlleWdudnFrdW5sb2VoaXdlIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTY3OTM3NjQsImV4cCI6MjExMjM2OTc2NH0.SrWfP8PeSmDO5MPpQwiy3Xkp1sfhMd_-eVLCbhizM7A';

  /// Calls use WebRTC. STUN works for most Wi-Fi/4G pairs; add a TURN server here
  /// (url, username, credential) if some networks cannot connect.
  static const List<Map<String, dynamic>> iceServers = [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
    {'urls': 'stun:stun.cloudflare.com:3478'},
    // free public relay (TURN): lets calls connect on mobile data / strict networks
    {'urls': 'turn:openrelay.metered.ca:80', 'username': 'openrelayproject', 'credential': 'openrelayproject'},
    {'urls': 'turn:openrelay.metered.ca:443', 'username': 'openrelayproject', 'credential': 'openrelayproject'},
    {'urls': 'turn:openrelay.metered.ca:443?transport=tcp', 'username': 'openrelayproject', 'credential': 'openrelayproject'},
  ];
}
