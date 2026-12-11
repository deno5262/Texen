import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../call_log.dart';
import '../l10n.dart';
import '../models.dart';
import '../widgets/hud.dart';

/// Search the messages of one chat, with date filters.
class ChatSearchScreen extends StatefulWidget {
  final ConvInfo info;
  const ChatSearchScreen({super.key, required this.info});
  @override
  State<ChatSearchScreen> createState() => _ChatSearchScreenState();
}

class _ChatSearchScreenState extends State<ChatSearchScreen> {
  final _db = Supabase.instance.client;
  final _ctl = TextEditingController();
  Timer? _deb;
  String _range = 'all'; // all | 3 | 7 | 30 | custom
  DateTimeRange? _custom;
  List<Map<String, dynamic>> _res = [];
  bool _busy = false;
  bool _done = false;

  @override
  void dispose() {
    _deb?.cancel();
    _ctl.dispose();
    super.dispose();
  }

  void _kick() {
    _deb?.cancel();
    _deb = Timer(const Duration(milliseconds: 350), _run);
  }

  Future<void> _run() async {
    final q = _ctl.text.trim();
    if (q.isEmpty && _range == 'all') {
      if (mounted) setState(() { _res = []; _done = false; });
      return;
    }
    setState(() => _busy = true);
    try {
      var qb = _db.from('messages').select().eq('conversation_id', widget.info.id).eq('kind', 'text');
      if (q.isNotEmpty) qb = qb.ilike('body', '%${q.replaceAll('%', '').replaceAll('_', r'\_')}%');
      final now = DateTime.now();
      DateTime? from;
      DateTime? to;
      if (_range == '3' || _range == '7' || _range == '30') {
        from = now.subtract(Duration(days: int.parse(_range)));
      } else if (_range == 'custom' && _custom != null) {
        from = DateTime(_custom!.start.year, _custom!.start.month, _custom!.start.day);
        to = DateTime(_custom!.end.year, _custom!.end.month, _custom!.end.day).add(const Duration(days: 1));
      }
      if (from != null) qb = qb.gte('created_at', from.toUtc().toIso8601String());
      if (to != null) qb = qb.lt('created_at', to.toUtc().toIso8601String());
      final rows = await qb.order('created_at', ascending: false).limit(150);
      if (!mounted) return;
      setState(() {
        _res = [
          for (final r in rows)
            if (r['deleted_at'] == null && !CallLog.isCall((r['body'] as String?) ?? '')) Map<String, dynamic>.from(r)
        ];
        _busy = false;
        _done = true;
      });
    } catch (_) {
      if (mounted) setState(() { _busy = false; _done = true; });
    }
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
      initialDateRange: _custom,
    );
    if (r != null) {
      setState(() {
        _custom = r;
        _range = 'custom';
      });
      _run();
    }
  }

  Widget _chip(String value, String label) {
    final on = _range == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: on,
        selectedColor: HC.cyan.withOpacity(0.3),
        backgroundColor: HC.panel2,
        labelStyle: TextStyle(color: on ? HC.cyan : HC.text, fontSize: 13),
        side: BorderSide(color: on ? HC.cyan : HC.border),
        onSelected: (_) {
          if (value == 'custom') {
            _pickRange();
          } else {
            setState(() => _range = value);
            _run();
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final me = _db.auth.currentUser?.id ?? '';
    final fmt = DateFormat('d MMM yyyy, h:mm a');
    final customLabel = _custom == null
        ? t(context, 'pickDates')
        : '${DateFormat('d MMM').format(_custom!.start)} – ${DateFormat('d MMM').format(_custom!.end)}';
    return Scaffold(
      appBar: AppBar(title: Text(t(context, 'searchChat')), backgroundColor: Colors.transparent),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
          child: HudField(
            controller: _ctl,
            hint: t(context, 'searchMsgHint'),
            pill: true,
            prefix: Icon(Icons.search, color: HC.dim),
            onChanged: (_) => _kick(),
          ),
        ),
        SizedBox(
          height: 44,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 14), children: [
            _chip('all', t(context, 'rangeAll')),
            _chip('3', t(context, 'range3')),
            _chip('7', t(context, 'range7')),
            _chip('30', t(context, 'range30')),
            _chip('custom', customLabel),
          ]),
        ),
        if (_busy) LinearProgressIndicator(color: HC.cyan, backgroundColor: HC.panel),
        Expanded(
          child: _res.isEmpty
              ? Center(child: Text(t(context, _done ? 'noResults' : 'searchMsgDesc'), style: TextStyle(color: HC.dim)))
              : ListView.separated(
                  itemCount: _res.length,
                  separatorBuilder: (_, __) => Divider(height: 1, color: HC.border),
                  itemBuilder: (_, i) {
                    final m = _res[i];
                    final mine = m['sender_id'] == me;
                    final who = mine ? t(context, 'you') : Nick.of(widget.info.member(m['sender_id'] as String));
                    return ListTile(
                      title: Text((m['body'] as String?) ?? '', maxLines: 3, overflow: TextOverflow.ellipsis),
                      subtitle: Text('$who · ${fmt.format(DateTime.parse(m['created_at'] as String).toLocal())}',
                          style: TextStyle(color: HC.dim, fontSize: 12)),
                      onTap: () => showModalBottomSheet(
                        context: context,
                        backgroundColor: HC.panel,
                        builder: (_) => SafeArea(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('$who · ${fmt.format(DateTime.parse(m['created_at'] as String).toLocal())}',
                                  style: TextStyle(color: HC.dim, fontSize: 12)),
                              const SizedBox(height: 10),
                              SelectableText((m['body'] as String?) ?? '', style: const TextStyle(fontSize: 17)),
                            ]),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
