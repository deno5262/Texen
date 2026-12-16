package com.texgen.tgshortcut;

import android.app.DownloadManager;
import android.content.Context;
import android.media.MediaExtractor;
import android.media.MediaMetadataRetriever;
import android.media.MediaMuxer;
import android.net.Uri;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import java.nio.ByteBuffer;
import android.media.MediaCodec;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.PorterDuff;
import android.graphics.PorterDuffXfermode;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Typeface;
import java.io.ByteArrayOutputStream;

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
        if ("circle".equals(call.method)) {
            try {
                byte[] in = call.argument("icon");
                String nm = call.argument("name");
                Bitmap b = makeRound(in, nm == null ? "?" : nm);
                ByteArrayOutputStream bo = new ByteArrayOutputStream();
                b.compress(Bitmap.CompressFormat.PNG, 100, bo);
                result.success(bo.toByteArray());
            } catch (Throwable t) {
                result.success(null);
            }
            return;
        }
        if ("download".equals(call.method)) {
            try {
                String url = call.argument("url");
                String name = call.argument("name");
                DownloadManager dm = (DownloadManager) context.getSystemService(Context.DOWNLOAD_SERVICE);
                DownloadManager.Request rq = new DownloadManager.Request(Uri.parse(url));
                rq.setTitle(name);
                rq.setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED);
                rq.setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, "TextGen/" + name);
                dm.enqueue(rq);
                result.success(true);
            } catch (Throwable t) {
                result.success(false);
            }
            return;
        }
        if ("trimVideo".equals(call.method)) {
            final String src = call.argument("src");
            final String dst = call.argument("dst");
            final long a = ((Number) call.argument("startMs")).longValue() * 1000L;
            final long b = ((Number) call.argument("endMs")).longValue() * 1000L;
            final Handler main = new Handler(Looper.getMainLooper());
            new Thread(new Runnable() {
                @Override
                public void run() {
                    final boolean ok = trim(src, dst, a, b);
                    main.post(new Runnable() {
                        @Override
                        public void run() {
                            result.success(ok);
                        }
                    });
                }
            }).start();
            return;
        }
        if ("bubbleShow".equals(call.method)) {
            try {
                String n = call.argument("name");
                String tx = call.argument("text");
                String cv = call.argument("conv");
                byte[] ic = call.argument("icon");
                NativeBubble.show(context, n, tx, ic, cv, call.<String>argument("url"), call.<String>argument("anon"),
                        call.<String>argument("token"), call.<String>argument("uid"), call.<String>argument("avatarUrl"));
                result.success(NativeBubble.canDraw(context));
            } catch (Throwable t) {
                result.success(false);
            }
            return;
        }
        if ("bubbleState".equals(call.method)) {
            result.success(NativeBubble.state());
            return;
        }
        if ("bubbleRead".equals(call.method)) {
            NativeBubble.markRead(call.<String>argument("conv"));
            result.success(true);
            return;
        }
        if ("bubbleOpenApp".equals(call.method)) {
            NativeBubble.openApp(call.<String>argument("conv"));
            result.success(true);
            return;
        }
        if ("bubbleHide".equals(call.method)) {
            try { NativeBubble.hide(context); } catch (Throwable t) { }
            result.success(true);
            return;
        }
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
            Bitmap bmp = makeRound(icon, name);
            IconCompat ic = IconCompat.createWithBitmap(bmp);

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

    /** Centre-crops to a square and masks to a circle with a thin cyan ring; no picture -> letter on dark disc. */
    private static Bitmap makeRound(byte[] data, String name) {
        final int size = 192;
        Bitmap out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(out);
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
        Bitmap src = null;
        if (data != null && data.length > 0) src = BitmapFactory.decodeByteArray(data, 0, data.length);
        if (src != null) {
            int side = Math.min(src.getWidth(), src.getHeight());
            Rect from = new Rect((src.getWidth() - side) / 2, (src.getHeight() - side) / 2,
                    (src.getWidth() + side) / 2, (src.getHeight() + side) / 2);
            RectF to = new RectF(0, 0, size, size);
            c.drawARGB(0, 0, 0, 0);
            p.setColor(0xFF000000);
            c.drawOval(to, p);
            p.setXfermode(new PorterDuffXfermode(PorterDuff.Mode.SRC_IN));
            c.drawBitmap(src, from, to, p);
            p.setXfermode(null);
        } else {
            p.setColor(0xFF0C1626);
            c.drawCircle(size / 2f, size / 2f, size / 2f, p);
            p.setColor(0xFF4DD0FF);
            p.setTextAlign(Paint.Align.CENTER);
            p.setTypeface(Typeface.DEFAULT_BOLD);
            p.setTextSize(size * 0.5f);
            String l = (name == null || name.isEmpty()) ? "?" : name.substring(0, name.offsetByCodePoints(0, 1)).toUpperCase();
            c.drawText(l, size / 2f, size / 2f - (p.descent() + p.ascent()) / 2f, p);
        }
        Paint ring = new Paint(Paint.ANTI_ALIAS_FLAG);
        ring.setStyle(Paint.Style.STROKE);
        ring.setStrokeWidth(6);
        ring.setColor(0xFF4DD0FF);
        c.drawCircle(size / 2f, size / 2f, size / 2f - 3, ring);
        return out;
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
    }

    /** Cuts a video without re-encoding (no quality loss; starts at the nearest earlier key frame). */
    static boolean trim(String src, String dst, long startUs, long endUs) {
        MediaExtractor ex = new MediaExtractor();
        MediaMuxer mux = null;
        try {
            ex.setDataSource(src);
            mux = new MediaMuxer(dst, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4);
            int n = ex.getTrackCount();
            int[] map = new int[n];
            int maxIn = 1 << 20;
            for (int i = 0; i < n; i++) {
                ex.selectTrack(i);
                android.media.MediaFormat f = ex.getTrackFormat(i);
                map[i] = mux.addTrack(f);
                if (f.containsKey(android.media.MediaFormat.KEY_MAX_INPUT_SIZE)) {
                    maxIn = Math.max(maxIn, f.getInteger(android.media.MediaFormat.KEY_MAX_INPUT_SIZE));
                }
            }
            try {
                MediaMetadataRetriever r = new MediaMetadataRetriever();
                r.setDataSource(src);
                String rot = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION);
                if (rot != null) mux.setOrientationHint(Integer.parseInt(rot));
                r.release();
            } catch (Throwable ignored) { }
            mux.start();
            ex.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC);
            ByteBuffer buf = ByteBuffer.allocate(maxIn);
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            long base = -1;
            while (true) {
                int size = ex.readSampleData(buf, 0);
                if (size < 0) break;
                long t = ex.getSampleTime();
                if (t > endUs) break;
                if (base < 0) base = t;
                info.offset = 0;
                info.size = size;
                info.presentationTimeUs = Math.max(0, t - base);
                info.flags = ex.getSampleFlags();
                mux.writeSampleData(map[ex.getSampleTrackIndex()], buf, info);
                ex.advance();
            }
            mux.stop();
            mux.release();
            ex.release();
            return true;
        } catch (Throwable t) {
            try { if (mux != null) mux.release(); } catch (Throwable ignored) { }
            try { ex.release(); } catch (Throwable ignored) { }
            return false;
        }
    }
}
