import 'package:flutter/material.dart';

import '../l10n.dart';
import '../services/template_service.dart';
import '../widgets/hud.dart';

/// Create / edit the templates that are wrapped around your messages.
class TemplatesScreen extends StatefulWidget {
  const TemplatesScreen({super.key});
  @override
  State<TemplatesScreen> createState() => _TemplatesScreenState();
}

class _TemplatesScreenState extends State<TemplatesScreen> {
  @override
  void initState() {
    super.initState();
    Templates.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  String _typeName(String t0) =>
      t(context, t0 == 'question' ? 'tplQuestion' : (t0 == 'normal' ? 'tplNormal' : 'tplAll'));

  Future<void> _edit([MsgTemplate? tp]) async {
    final name = TextEditingController(text: tp?.name ?? '');
    final pat = TextEditingController(text: tp?.pattern ?? '{msg}...!!');
    var type = tp?.type ?? 'all';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          backgroundColor: HC.panel,
          title: Text(t(ctx, 'tplAdd')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: name, decoration: InputDecoration(labelText: t(ctx, 'tplName'))),
              const SizedBox(height: 10),
              TextField(
                controller: pat,
                onChanged: (_) => set(() {}),
                decoration: InputDecoration(labelText: t(ctx, 'tplPattern')),
              ),
              const SizedBox(height: 12),
              Text(t(ctx, 'tplFor'), style: TextStyle(color: HC.dim, fontSize: 12)),
              Wrap(spacing: 8, children: [
                for (final k in ['all', 'question', 'normal'])
                  ChoiceChip(
                    label: Text(t(ctx, k == 'question' ? 'tplQuestion' : (k == 'normal' ? 'tplNormal' : 'tplAll'))),
                    selected: type == k,
                    onSelected: (_) => set(() => type = k),
                  ),
              ]),
              const SizedBox(height: 12),
              Text('${t(ctx, 'tplPreview')}:', style: TextStyle(color: HC.dim, fontSize: 12)),
              Text(MsgTemplate('', type, pat.text).apply('Kale scoll a taratari eso'),
                  style: TextStyle(color: HC.cyan, fontSize: 16)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t(ctx, 'cancel'))),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t(ctx, 'save'))),
          ],
        ),
      ),
    );
    if (ok != true || pat.text.isEmpty) return;
    final n = name.text.trim().isEmpty ? pat.text : name.text.trim();
    if (tp == null) {
      Templates.list.add(MsgTemplate(n, type, pat.text));
    } else {
      tp
        ..name = n
        ..type = type
        ..pattern = pat.text;
    }
    await Templates.save();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(t(context, 'tplTitle')), backgroundColor: Colors.transparent),
      floatingActionButton: FloatingActionButton(
        backgroundColor: HC.cyan,
        foregroundColor: HC.onCyan,
        onPressed: () => _edit(),
        child: const Icon(Icons.add),
      ),
      body: ListView(children: [
        SwitchListTile(
          activeColor: HC.cyan,
          title: Text(t(context, 'tplAuto')),
          subtitle: Text(t(context, 'tplAutoSub'), style: TextStyle(color: HC.dim, fontSize: 12)),
          value: Templates.auto,
          onChanged: (v) async {
            Templates.auto = v;
            await Templates.save();
            if (mounted) setState(() {});
          },
        ),
        const Divider(),
        if (Templates.list.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(child: Text(t(context, 'tplEmpty'), style: TextStyle(color: HC.dim))),
          ),
        for (final tp in Templates.list)
          ListTile(
            leading: Icon(Icons.auto_awesome, color: HC.cyan),
            title: Text(tp.apply('Kale scoll a taratari eso')),
            subtitle: Text('${tp.name} • ${_typeName(tp.type)}', style: TextStyle(color: HC.dim, fontSize: 12)),
            onTap: () => _edit(tp),
            trailing: IconButton(
              icon: Icon(Icons.delete_outline, color: HC.red),
              onPressed: () async {
                Templates.list.remove(tp);
                await Templates.save();
                if (mounted) setState(() {});
              },
            ),
          ),
        const SizedBox(height: 80),
      ]),
    );
  }
}
