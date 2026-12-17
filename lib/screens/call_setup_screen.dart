import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/material.dart';

import '../l10n.dart';
import '../widgets/hud.dart';

/// One place to switch on everything a phone needs so calls ring with the app closed / locked.
/// (Many phones, especially Xiaomi / Redmi / Poco, block this by default.)
class CallSetupScreen extends StatelessWidget {
  const CallSetupScreen({super.key});
  static const _pkg = 'com.texgen.texgen';

  Future<void> _go(BuildContext c, AndroidIntent i) async {
    try {
      await i.launch();
    } catch (_) {
      if (c.mounted) ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(t(c, 'csNotOnPhone'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget row(IconData icon, String title, String sub, AndroidIntent i) => ListTile(
          leading: Icon(icon, color: HC.cyan),
          title: Text(title),
          subtitle: Text(sub, style: TextStyle(color: HC.dim, fontSize: 12)),
          trailing: Icon(Icons.chevron_right, color: HC.dim),
          onTap: () => _go(context, i),
        );
    return Scaffold(
      appBar: AppBar(backgroundColor: HC.bg, elevation: 0, title: Text(t(context, 'csTitle'))),
      body: ListView(children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(t(context, 'csIntro'), style: TextStyle(color: HC.dim, height: 1.4)),
        ),
        row(Icons.notifications_active_outlined, t(context, 'csNotif'), t(context, 'csNotifSub'),
            const AndroidIntent(action: 'android.settings.APP_NOTIFICATION_SETTINGS', arguments: {'android.provider.extra.APP_PACKAGE': _pkg})),
        row(Icons.fullscreen, t(context, 'csFull'), t(context, 'csFullSub'),
            const AndroidIntent(action: 'android.settings.MANAGE_APP_USE_FULL_SCREEN_INTENT', data: 'package:$_pkg')),
        row(Icons.battery_charging_full, t(context, 'csBattery'), t(context, 'csBatterySub'),
            const AndroidIntent(action: 'android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS', data: 'package:$_pkg')),
        row(Icons.play_circle_outline, t(context, 'csAuto'), t(context, 'csAutoSub'),
            const AndroidIntent(componentName: 'com.miui.permcenter.autostart.AutoStartManagementActivity', package: 'com.miui.securitycenter')),
        row(Icons.layers_outlined, t(context, 'csOverlay'), t(context, 'csOverlaySub'),
            const AndroidIntent(action: 'android.settings.action.MANAGE_OVERLAY_PERMISSION', data: 'package:$_pkg')),
        row(Icons.apps, t(context, 'csInfo'), t(context, 'csInfoSub'),
            const AndroidIntent(action: 'android.settings.APPLICATION_DETAILS_SETTINGS', data: 'package:$_pkg')),
      ]),
    );
  }
}
