/// Call history entries are stored as ordinary chat messages with a special body.
class CallLog {
  static const prefix = '​​CALL|';

  static bool isCall(Object? body) => body is String && body.startsWith(prefix);

  /// type: voice | video, status: completed | missed
  static String build(bool video, bool completed, int seconds) =>
      '$prefix${video ? 'video' : 'voice'}|${completed ? 'completed' : 'missed'}|$seconds';

  static ({bool video, bool completed, int seconds}) parse(String body) {
    final a = body.substring(prefix.length).split('|');
    return (
      video: a.isNotEmpty && a[0] == 'video',
      completed: a.length > 1 && a[1] == 'completed',
      seconds: a.length > 2 ? int.tryParse(a[2]) ?? 0 : 0,
    );
  }

  static String mmss(int s) => '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}
