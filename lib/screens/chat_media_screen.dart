import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../services/media_service.dart';
import '../widgets/hud.dart';

final _urlRe = RegExp(r'(https?://[^\s]+)', caseSensitive: false);

/// Photos, voice messages and links of one chat.
class ChatMediaScreen extends StatefulWidget {
  final String convId;
  const ChatMediaScreen({super.key, required this.convId});
  @override
  State<ChatMediaScreen> createState() => _ChatMediaScreenState();
}

class _ChatMediaScreenState extends State<ChatMediaScreen> {
  final _db = Supabase.instance.client;
  bool _loading = true;
  List<Map<String, dynamic>> _photos = [], _voices = [];
  List<_Link> _links = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await _db
          .from('messages')
          .select('id,kind,body,media_url,created_at,duration_ms')
          .eq('conversation_id', widget.convId)
          .isFilter('deleted_at', null)
          .order('created_at', ascending: false)
          .limit(600);
      final photos = <Map<String, dynamic>>[], voices = <Map<String, dynamic>>[];
      final links = <_Link>[];
      for (final r in rows) {
        final m = Map<String, dynamic>.from(r);
        if (m['kind'] == 'image' && m['media_url'] != null) {
          photos.add(m);
        } else if (m['kind'] == 'voice' && m['media_url'] != null) {
          voices.add(m);
        } else if (m['kind'] == 'text') {
          for (final x in _urlRe.allMatches((m['body'] as String?) ?? '')) {
            links.add(_Link(x.group(1)!, DateTime.tryParse(m['created_at'] as String? ?? '')));
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _photos = photos;
        _voices = voices;
        _links = links;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _empty() => Center(child: Text(t(context, 'iEmpty'), style: TextStyle(color: HC.dim)));

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: HC.bg,
          elevation: 0,
          title: Text(t(context, 'iMedia')),
          bottom: TabBar(
            indicatorColor: HC.cyan,
            labelColor: HC.cyan,
            unselectedLabelColor: HC.dim,
            tabs: [
              Tab(text: '${t(context, 'iPhotos')} (${_photos.length})'),
              Tab(text: '${t(context, 'iVoices')} (${_voices.length})'),
              Tab(text: '${t(context, 'iLinks')} (${_links.length})'),
            ],
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(children: [
                _photos.isEmpty
                    ? _empty()
                    : GridView.builder(
                        padding: const EdgeInsets.all(4),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3, mainAxisSpacing: 4, crossAxisSpacing: 4),
                        itemCount: _photos.length,
                        itemBuilder: (_, i) => _Thumb(path: _photos[i]['media_url'] as String),
                      ),
                _voices.isEmpty
                    ? _empty()
                    : ListView(children: [
                        for (final v in _voices)
                          ListTile(
                            leading: Icon(Icons.mic, color: HC.cyan),
                            title: Text(_fmt(v['created_at'] as String?)),
                            trailing: Text(_dur(v['duration_ms'] as int?), style: TextStyle(color: HC.dim)),
                          ),
                      ]),
                _links.isEmpty
                    ? _empty()
                    : ListView(children: [
                        for (final l in _links)
                          ListTile(
                            leading: Icon(Icons.link, color: HC.cyan),
                            title: Text(l.url, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: HC.cyan)),
                            subtitle: Text(_fmt(l.at?.toIso8601String()), style: TextStyle(color: HC.dim, fontSize: 12)),
                            onTap: () async {
                              try {
                                await AndroidIntent(action: 'action_view', data: l.url).launch();
                              } catch (_) {}
                            },
                          ),
                      ]),
              ]),
      ),
    );
  }

  String _fmt(String? iso) {
    final d = DateTime.tryParse(iso ?? '')?.toLocal();
    if (d == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}  ${two(d.hour)}:${two(d.minute)}';
  }

  String _dur(int? ms) {
    final s = ((ms ?? 0) / 1000).round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }
}

class _Link {
  final String url;
  final DateTime? at;
  _Link(this.url, this.at);
}

class _Thumb extends StatelessWidget {
  final String path;
  const _Thumb({required this.path});
  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: Media.signed(path),
      builder: (_, snap) {
        if (!snap.hasData) return Container(color: HC.panel);
        final url = snap.data!;
        return GestureDetector(
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => Scaffold(
                        backgroundColor: Colors.black,
                        appBar: AppBar(backgroundColor: Colors.black),
                        body: Center(child: InteractiveViewer(child: Image.network(url))),
                      ))),
          child: Image.network(url, fit: BoxFit.cover),
        );
      },
    );
  }
}
