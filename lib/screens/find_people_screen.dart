import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../widgets/hud.dart';

/// Search any TextGen user by name, or by exact e-mail. Pops with the chosen profile map.
class FindPeopleScreen extends StatefulWidget {
  const FindPeopleScreen({super.key});
  @override
  State<FindPeopleScreen> createState() => _FindPeopleScreenState();
}

class _FindPeopleScreenState extends State<FindPeopleScreen> {
  final _ctl = TextEditingController();
  Timer? _deb;
  List<Map<String, dynamic>> _res = [];
  bool _busy = false;
  bool _searched = false;

  @override
  void dispose() {
    _deb?.cancel();
    _ctl.dispose();
    super.dispose();
  }

  void _changed(String v) {
    _deb?.cancel();
    _deb = Timer(const Duration(milliseconds: 350), () => _search(v));
  }

  Future<void> _search(String v) async {
    if (v.trim().length < 2) {
      if (mounted) setState(() { _res = []; _searched = false; });
      return;
    }
    setState(() => _busy = true);
    try {
      final r = await Supabase.instance.client.rpc('search_users', params: {'q': v.trim()});
      if (!mounted) return;
      setState(() {
        _res = [for (final x in (r as List)) Map<String, dynamic>.from(x as Map)];
        _searched = true;
        _busy = false;
      });
    } catch (_) {
      if (mounted) setState(() { _busy = false; _searched = true; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(t(context, 'addFriend')), backgroundColor: Colors.transparent),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
          child: HudField(
            controller: _ctl,
            hint: t(context, 'findHint'),
            pill: true,
            prefix: Icon(Icons.search, color: HC.dim),
            onChanged: _changed,
          ),
        ),
        if (_busy) LinearProgressIndicator(color: HC.cyan, backgroundColor: HC.panel),
        Expanded(
          child: _res.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(t(context, _searched ? 'noResults' : 'findDesc'),
                        style: TextStyle(color: HC.dim), textAlign: TextAlign.center),
                  ),
                )
              : ListView(children: [
                  for (final p in _res)
                    ListTile(
                      leading: Avatar(url: p['avatar_url'] as String?, name: (p['display_name'] as String?) ?? '?', radius: 26),
                      title: Text((p['display_name'] as String?) ?? ''),
                      subtitle: (p['bio'] as String?)?.isNotEmpty == true
                          ? Text(p['bio'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: HC.dim))
                          : null,
                      trailing: Icon(Icons.chat_bubble_outline, color: HC.cyan),
                      onTap: () => Navigator.pop(context, p),
                    ),
                ]),
        ),
      ]),
    );
  }
}
