package com.texgen.tgshortcut;

import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;

import androidx.annotation.NonNull;
import androidx.core.app.Person;
import androidx.core.content.pm.ShortcutInfoCompat;
import androidx.core.content.pm.ShortcutManagerCompat;
import androidx.core.graphics.drawable.IconCompat;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/** Publishes a long-lived conversation shortcut; Android then shows the sender picture on the left of the notification. */
public class TgShortcutPlugin implements FlutterPlugin, MethodCallHandler {
    private Context context;
    private MethodChannel channel;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), "textgen/shortcut");
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull Result result) {
        if (!"publish".equals(call.method)) {
            result.notImplemented();
            return;
        }
        try {
            String id = call.argument("id");
            String name = call.argument("name");
            byte[] icon = call.argument("icon");
            if (id == null || name == null) {
                result.success(false);
                return;
            }
            Bitmap bmp = null;
            if (icon != null && icon.length > 0) {
                bmp = BitmapFactory.decodeByteArray(icon, 0, icon.length);
            }
            IconCompat ic = bmp != null ? IconCompat.createWithBitmap(bmp) : null;

            Person.Builder pb = new Person.Builder().setName(name).setKey(id).setImportant(true);
            if (ic != null) pb.setIcon(ic);

            Intent intent = context.getPackageManager().getLaunchIntentForPackage(context.getPackageName());
            if (intent == null) intent = new Intent();
            intent.setAction(Intent.ACTION_VIEW);

            ShortcutInfoCompat.Builder sb = new ShortcutInfoCompat.Builder(context, id)
                    .setShortLabel(name)
                    .setLongLived(true)
                    .setIsConversation()
                    .setPerson(pb.build())
                    .setIntent(intent);
            if (ic != null) sb.setIcon(ic);

            ShortcutManagerCompat.pushDynamicShortcut(context, sb.build());
            result.success(true);
        } catch (Throwable t) {
            result.success(false);
        }
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
    }
}
