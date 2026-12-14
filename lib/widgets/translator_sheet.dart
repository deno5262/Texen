import 'package:flutter/material.dart';

import '../l10n.dart';
import '../services/translate_service.dart';
import 'hud.dart';

Future<String?> pickLanguage(BuildContext context, String title, String current, {bool allowOff = true}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: HC.panel,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.7,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          ),
          Expanded(
            child: ListView(children: [
              if (allowOff)
                ListTile(
                  title: Text(t(context, 'trOff')),
                  trailing: current.isEmpty ? Icon(Icons.check, color: HC.cyan) : null,
                  onTap: () => Navigator.pop(ctx, ''),
                ),
              for (final e in Translate.langs.entries)
                ListTile(
                  title: Text(e.value),
                  trailing: current == e.key ? Icon(Icons.check, color: HC.cyan) : null,
                  onTap: () => Navigator.pop(ctx, e.key),
                ),
            ]),
          ),
        ]),
      ),
    ),
  );
}

/// The small translator tab: language I read, language I send, auto switch (+ translate one message).
/// [onChanged] is called after every change so the caller can save it.
Future<void> showTranslatorSheet(
  BuildContext context,
  TrSettings st,
  void Function(TrSettings) onChanged, {
  VoidCallback? onTranslateThis,
}) {
  return showModalBottomSheet(
    context: context,
    backgroundColor: HC.panel,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) {
        void change(void Function() f) {
          f();
          set(() {});
          onChanged(st);
        }

        String nm(String c) => c.isEmpty ? t(ctx, 'trOff') : (Translate.langs[c] ?? c);
        return SafeArea(
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                Icon(Icons.translate, color: HC.cyan),
                const SizedBox(width: 10),
                Text(t(ctx, 'trTitle'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ]),
            ),
            ListTile(
              title: Text(t(ctx, 'trShowLang')),
              subtitle: Text(nm(st.showLang)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final v = await pickLanguage(ctx, t(ctx, 'trShowLang'), st.showLang);
                if (v != null) change(() => st.showLang = v);
              },
            ),
            ListTile(
              title: Text(t(ctx, 'trSendLang')),
              subtitle: Text(nm(st.sendLang)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final v = await pickLanguage(ctx, t(ctx, 'trSendLang'), st.sendLang);
                if (v != null) change(() => st.sendLang = v);
              },
            ),
            SwitchListTile(
              activeColor: HC.cyan,
              title: Text(t(ctx, 'trAuto')),
              subtitle: Text(t(ctx, 'trAutoSub'), style: TextStyle(color: HC.dim, fontSize: 12)),
              value: st.auto,
              onChanged: (v) => change(() => st.auto = v),
            ),
            SwitchListTile(
              activeColor: HC.cyan,
              title: Text(t(ctx, 'trBanglishSend')),
              subtitle: Text(t(ctx, 'trBanglishSendSub'), style: TextStyle(color: HC.dim, fontSize: 12)),
              value: st.banglishSend,
              onChanged: (v) => change(() => st.banglishSend = v),
            ),
            SwitchListTile(
              activeColor: HC.cyan,
              title: Text(t(ctx, 'trBanglishRead')),
              value: st.banglishRead,
              onChanged: (v) => change(() => st.banglishRead = v),
            ),
            SwitchListTile(
              activeColor: HC.cyan,
              title: Text(t(ctx, 'trPreview')),
              subtitle: Text(t(ctx, 'trPreviewSub'), style: TextStyle(color: HC.dim, fontSize: 12)),
              value: st.preview,
              onChanged: (v) => change(() => st.preview = v),
            ),
            if (onTranslateThis != null && !st.auto)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: HC.cyan, foregroundColor: HC.onCyan),
                    icon: const Icon(Icons.translate),
                    label: Text(t(ctx, 'trThis')),
                    onPressed: () {
                      Navigator.pop(ctx);
                      onTranslateThis();
                    },
                  ),
                ),
              ),
            const SizedBox(height: 6),
          ])),
        );
      },
    ),
  );
}
