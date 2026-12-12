"""flutter_overlay_window: Android restarts its service with a NULL intent after a crash or kill,
and the plugin then dies with a NullPointerException again and again. Make it stop quietly instead."""
import os
import re

roots = [os.path.expanduser('~'), os.environ.get('PUB_CACHE', '')]
done = False
for root in roots:
    if not root or not os.path.isdir(root):
        continue
    for d, _, files in os.walk(root):
        if 'flutter_overlay_window' in d and 'OverlayService.java' in files:
            f = os.path.join(d, 'OverlayService.java')
            s = open(f).read()
            n = re.sub(r'(public int onStartCommand\(Intent intent, int flags, int startId\)\s*\{)',
                       r'\1\n        if (intent == null) { stopSelf(); return START_NOT_STICKY; }', s, count=1)
            n = n.replace('return START_STICKY;', 'return START_NOT_STICKY;')
            open(f, 'w').write(n)
            print('patched', f, 'changed' if n != s else 'NO CHANGE')
            done = True
print('overlay patch done' if done else 'overlay plugin source not found')
