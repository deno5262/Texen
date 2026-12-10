import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../widgets/hud.dart';

final _db = Supabase.instance.client;

/// Pops with the new conversation id.
class NewGroupScreen extends StatefulWidget {
  final String? preselected;
  const NewGroupScreen({super.key, this.preselected});
  @override
  State<NewGroupScreen> createState() => _NewGroupScreenState();
}

class _NewGroupScreenState extends State<NewGroupScreen> {
  final _title = TextEditingController();
  final Set<String> _picked = {};
  List<Map<String, dynamic>> _people = [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.preselected != null) _picked.add(widget.preselected!);
    _db
        .from('profiles')
        .select()
        .neq('id', _db.auth.currentUser!.id)
        .order('display_name')
        .limit(300)
        .then((rows) {
      if (mounted) setState(() => _people = [for (final r in rows) Map<String, dynamic>.from(r)]);
    });
  }

  Future<void> _create() async {
    setState(() => _busy = true);
    try {
      final id = await _db.rpc('create_group', params: {
        'group_title': _title.text.trim(),
        'member_ids': _picked.toList(),
      });
      if (mounted) Navigator.pop(context, id as String);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(context, 'failed'))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _title.text.trim().isNotEmpty && _picked.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(t(context, 'newGroup')),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: HudField(
            controller: _title,
            hint: t(context, 'groupName'),
            capitalization: TextCapitalization.words,
            onChanged: (_) => setState(() {}),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Align(
              alignment: Alignment.centerLeft,
              child: Text('${t(context, 'pickMembers')} (${_picked.length})', style: const TextStyle(color: HC.dim))),
        ),
        Expanded(
          child: ListView(children: [
            for (final p in _people)
              CheckboxListTile(
                value: _picked.contains(p['id']),
                activeColor: HC.cyan,
                checkColor: HC.onCyan,
                secondary: Avatar(url: p['avatar_url'] as String?, name: p['display_name'] as String),
                title: Text(p['display_name'] as String),
                onChanged: (v) => setState(() {
                  if (v == true) {
                    _picked.add(p['id'] as String);
                  } else {
                    _picked.remove(p['id']);
                  }
                }),
              ),
          ]),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: HudButton(label: t(context, 'create'), busy: _busy, onPressed: ready ? _create : null),
          ),
        ),
      ]),
    );
  }
}
