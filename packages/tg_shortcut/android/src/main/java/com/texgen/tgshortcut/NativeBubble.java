package com.texgen.tgshortcut;

import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.text.InputType;
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

/**
 * Chat bubble drawn directly with WindowManager (no Flutter view).
 * One draggable head for ALL chats, a red unread counter, and a Messenger-like pull-down panel with
 * conversation tabs, the messages and a reply box.
 */
public class NativeBubble {
    static class Msg {
        String text;
        boolean mine;
        String state = ""; // "", "sending", "queued"
    }

    static class Conv {
        String id, name, avatarUrl;
        Bitmap avatar;
        int unread;
        final List<Msg> msgs = new ArrayList<>();
    }

    private static final Handler H = new Handler(Looper.getMainLooper());
    private static final List<Conv> convs = new ArrayList<>(); // newest activity first
    private static String selId = "";
    private static String authUrl = "", authAnon = "", authToken = "", authUid = "";

    private static WindowManager wm;
    private static Context ctx;
    private static FrameLayout head, card;
    private static FrameLayout target;
    private static boolean snapped;
    private static boolean panelOpen;
    private static android.app.Activity panelActivity;
    private static TextView badge;
    private static ImageView headImg;
    private static WindowManager.LayoutParams headLp;
    private static final Runnable hideCard = new Runnable() {
        public void run() { removeCard(); }
    };

    private static final int CYAN = Color.parseColor("#00E5FF");
    private static final int BG = Color.parseColor("#0B1220");
    private static final int RED = Color.parseColor("#FF3B30");

    private static int dp(float v) {
        return (int) (v * ctx.getResources().getDisplayMetrics().density + 0.5f);
    }

    private static int[] screen() {
        DisplayMetrics m = new DisplayMetrics();
        wm.getDefaultDisplay().getRealMetrics(m);
        return new int[]{m.widthPixels, m.heightPixels};
    }

    private static int statusBar() {
        int id = ctx.getResources().getIdentifier("status_bar_height", "dimen", "android");
        return id > 0 ? ctx.getResources().getDimensionPixelSize(id) : dp(24);
    }

    private static int type() {
        return Build.VERSION.SDK_INT >= 26 ? WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                : WindowManager.LayoutParams.TYPE_PHONE;
    }

    private static WindowManager.LayoutParams lp(int w, int h, int x, int y, boolean focusable) {
        int flags = WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS;
        if (!focusable) flags |= WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE;
        else flags |= WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH;
        WindowManager.LayoutParams p = new WindowManager.LayoutParams(w, h, type(), flags, PixelFormat.TRANSLUCENT);
        p.gravity = Gravity.TOP | Gravity.START;
        p.x = x;
        p.y = y;
        if (focusable) p.softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING;
        return p;
    }

    public static boolean canDraw(Context c) {
        return Build.VERSION.SDK_INT < 23 || Settings.canDrawOverlays(c);
    }

    // ---------------------------------------------------------------- entry points

    public static void show(final Context c, final String name, final String text, final byte[] icon, final String conv,
                            final String url, final String anon, final String token, final String uid, final String avatarUrl) {
        H.post(new Runnable() {
            public void run() {
                try {
                    ctx = c.getApplicationContext();
                    if (!canDraw(ctx)) return;
                    wm = (WindowManager) ctx.getSystemService(Context.WINDOW_SERVICE);
                    if (url != null && url.length() > 0) {
                        authUrl = url;
                        authAnon = anon == null ? "" : anon;
                        authToken = token == null ? "" : token;
                        authUid = uid == null ? "" : uid;
                    }
                    String id = conv == null ? "" : conv;
                    if (id.length() == 0) id = "_" + (name == null ? "" : name);
                    Conv cv = null;
                    for (Conv x : convs) if (x.id.equals(id)) cv = x;
                    if (cv == null) {
                        cv = new Conv();
                        cv.id = id;
                    } else {
                        convs.remove(cv);
                    }
                    convs.add(0, cv);
                    while (convs.size() > 12) convs.remove(convs.size() - 1);
                    cv.name = name == null ? "" : name;
                    if (icon != null && icon.length > 0) {
                        try { cv.avatar = BitmapFactory.decodeByteArray(icon, 0, icon.length); } catch (Throwable t) { }
                    }
                    Msg m = new Msg();
                    m.text = text == null ? "" : text;
                    cv.msgs.add(m);
                    while (cv.msgs.size() > 30) cv.msgs.remove(0);
                    cv.avatarUrl = avatarUrl == null ? cv.avatarUrl : avatarUrl;
                    boolean seen = panelOpen && selId.equals(cv.id);
                    if (!seen) cv.unread++;
                    ensureHead();
                    updateHead();
                    if (!panelOpen) showCard(cv, m.text);
                } catch (Throwable t) {
                    // never crash the app because of the bubble
                }
            }
        });
    }

    public static void hide(final Context c) {
        H.post(new Runnable() {
            public void run() {
                try {
                    if (wm == null) return;
                    removeCard();
                    removeTarget();
                    closePanel();
                    if (head != null) { wm.removeView(head); head = null; }
                    convs.clear();
                } catch (Throwable t) { }
            }
        });
    }

    private static SharedPreferences sp() {
        return ctx.getSharedPreferences("tg_bubble", Context.MODE_PRIVATE);
    }

    // ---------------------------------------------------------------- the head

    private static void ensureHead() {
        if (head != null) return;
        final int size = dp(58);
        int[] s = screen();
        int x = sp().getInt("x", s[0] - size - dp(6));
        int y = sp().getInt("y", Math.max(statusBar() + dp(80), s[1] / 4));
        headLp = lp(size, size, x, y, false);
        clampHead();

        head = new FrameLayout(ctx);
        headImg = new ImageView(ctx);
        headImg.setScaleType(ImageView.ScaleType.CENTER_CROP);
        GradientDrawable ring = new GradientDrawable();
        ring.setShape(GradientDrawable.OVAL);
        ring.setColor(BG);
        ring.setStroke(dp(2.5f), CYAN);
        headImg.setBackground(ring);
        headImg.setClipToOutline(true);
        int pad = dp(3);
        headImg.setPadding(pad, pad, pad, pad);
        head.addView(headImg, new FrameLayout.LayoutParams(size, size));

        badge = new TextView(ctx);
        badge.setTextColor(Color.WHITE);
        badge.setTextSize(11);
        badge.setTypeface(Typeface.DEFAULT_BOLD);
        badge.setGravity(Gravity.CENTER);
        GradientDrawable bd = new GradientDrawable();
        bd.setShape(GradientDrawable.OVAL);
        bd.setColor(RED);
        badge.setBackground(bd);
        FrameLayout.LayoutParams bp = new FrameLayout.LayoutParams(dp(22), dp(22));
        bp.gravity = Gravity.TOP | Gravity.END;
        head.addView(badge, bp);

        head.setOnTouchListener(new View.OnTouchListener() {
            float dx, dy, sx, sy;
            boolean moved;
            public boolean onTouch(View v, MotionEvent e) {
                switch (e.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        sx = e.getRawX(); sy = e.getRawY();
                        dx = headLp.x - sx; dy = headLp.y - sy;
                        moved = false;
                        return true;
                    case MotionEvent.ACTION_MOVE:
                        if (Math.abs(e.getRawX() - sx) > dp(6) || Math.abs(e.getRawY() - sy) > dp(6)) moved = true;
                        if (moved) {
                            headLp.x = (int) (e.getRawX() + dx);
                            headLp.y = (int) (e.getRawY() + dy);
                            clampHead();
                            showTarget();
                            magnet();
                            try { wm.updateViewLayout(head, headLp); } catch (Throwable t) { }
                            if (card != null) removeCard();
                        }
                        return true;
                    case MotionEvent.ACTION_UP:
                        if (moved && snapped) {
                            removeTarget();
                            hide(ctx);
                        } else if (moved) {
                            removeTarget();
                            sp().edit().putInt("x", headLp.x).putInt("y", headLp.y).apply();
                        } else {
                            if (panelOpen) closePanel(); else openPanel();
                        }
                        return true;
                }
                return false;
            }
        });
        wm.addView(head, headLp);
    }

    private static void clampHead() {
        int[] s = screen();
        int size = headLp.width;
        int minY = statusBar() + dp(4);
        if (headLp.x < 0) headLp.x = 0;
        if (headLp.x > s[0] - size) headLp.x = s[0] - size;
        if (headLp.y < minY) headLp.y = minY;
        if (headLp.y > s[1] - size - dp(48)) headLp.y = s[1] - size - dp(48);
    }

    private static int totalUnread() {
        int n = 0;
        for (Conv c : convs) n += c.unread;
        return n;
    }

    private static void updateHead() {
        if (head == null || convs.isEmpty()) return;
        Conv it = convs.get(0);
        if (it.avatar != null) headImg.setImageBitmap(it.avatar);
        else headImg.setImageDrawable(letter(it.name));
        int n = totalUnread();
        badge.setText(n > 99 ? "99+" : String.valueOf(n));
        badge.setVisibility(n > 0 ? View.VISIBLE : View.GONE);
    }

    private static android.graphics.drawable.Drawable letter(String name) {
        final String l = name != null && name.length() > 0 ? name.substring(0, 1).toUpperCase() : "?";
        return new android.graphics.drawable.Drawable() {
            public void draw(android.graphics.Canvas c) {
                android.graphics.Paint p = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
                p.setColor(CYAN);
                p.setTextSize(getBounds().height() * 0.45f);
                p.setTextAlign(android.graphics.Paint.Align.CENTER);
                Rect b = getBounds();
                c.drawText(l, b.centerX(), b.centerY() + p.getTextSize() * 0.35f, p);
            }
            public void setAlpha(int a) { }
            public void setColorFilter(android.graphics.ColorFilter f) { }
            public int getOpacity() { return PixelFormat.TRANSLUCENT; }
        };
    }

    private static GradientDrawable box(int color, float radiusDp, boolean stroke) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(color);
        g.setCornerRadius(dp(radiusDp));
        if (stroke) g.setStroke(dp(1), CYAN);
        return g;
    }

    private static ImageView avatarView(Conv c, int sizeDp, boolean selected) {
        ImageView av = new ImageView(ctx);
        av.setScaleType(ImageView.ScaleType.CENTER_CROP);
        GradientDrawable ring = new GradientDrawable();
        ring.setShape(GradientDrawable.OVAL);
        ring.setColor(BG);
        ring.setStroke(dp(selected ? 2.5f : 1), selected ? CYAN : Color.parseColor("#3A4A5E"));
        av.setBackground(ring);
        av.setClipToOutline(true);
        int p = dp(selected ? 3 : 1);
        av.setPadding(p, p, p, p);
        if (c.avatar != null) av.setImageBitmap(c.avatar); else av.setImageDrawable(letter(c.name));
        return av;
    }

    // ---------------------------------------------------------------- the small card

    private static void removeCard() {
        H.removeCallbacks(hideCard);
        try { if (card != null) wm.removeView(card); } catch (Throwable t) { }
        card = null;
    }

    private static void showCard(Conv cv, String text) {
        removeCard();
        int[] s = screen();
        int w = Math.min(dp(250), s[0] - headLp.width - dp(16));
        card = new FrameLayout(ctx);
        card.setBackground(box(BG, 16, true));
        LinearLayout col = new LinearLayout(ctx);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setPadding(dp(12), dp(8), dp(12), dp(8));
        TextView n = new TextView(ctx);
        n.setText(cv.name);
        n.setTextColor(CYAN);
        n.setTypeface(Typeface.DEFAULT_BOLD);
        n.setTextSize(13);
        n.setSingleLine(true);
        TextView t = new TextView(ctx);
        t.setText(text);
        t.setTextColor(Color.WHITE);
        t.setTextSize(13);
        t.setMaxLines(2);
        t.setEllipsize(android.text.TextUtils.TruncateAt.END);
        col.addView(n);
        col.addView(t);
        card.addView(col);
        card.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) { removeCard(); openPanel(); }
        });
        boolean right = headLp.x + headLp.width / 2 > s[0] / 2;
        int x = right ? headLp.x - w - dp(6) : headLp.x + headLp.width + dp(6);
        if (x < 0) x = 0;
        WindowManager.LayoutParams p = lp(w, WindowManager.LayoutParams.WRAP_CONTENT, x, headLp.y + dp(4), false);
        try { wm.addView(card, p); } catch (Throwable e) { card = null; return; }
        H.postDelayed(hideCard, 6000);
    }

    // ---------------------------------------------------------------- remove target (drag the head onto the X)

    private static void showTarget() {
        if (target != null) return;
        int sz = dp(64);
        int[] sc = screen();
        target = new FrameLayout(ctx);
        GradientDrawable g = new GradientDrawable();
        g.setShape(GradientDrawable.OVAL);
        g.setColor(Color.parseColor("#CC1B2A40"));
        g.setStroke(dp(2), Color.WHITE);
        target.setBackground(g);
        TextView x = new TextView(ctx);
        x.setText("\u2715");
        x.setTextColor(Color.WHITE);
        x.setTextSize(24);
        x.setGravity(Gravity.CENTER);
        target.addView(x, new FrameLayout.LayoutParams(sz, sz));
        WindowManager.LayoutParams p = lp(sz, sz, (sc[0] - sz) / 2, sc[1] - sz - dp(170), false);
        try { wm.addView(target, p); } catch (Throwable t) { target = null; }
    }

    private static void removeTarget() {
        try { if (target != null) wm.removeView(target); } catch (Throwable t) { }
        target = null;
        snapped = false;
    }

    private static void magnet() {
        if (target == null) return;
        int[] sc = screen();
        int tcx = sc[0] / 2, tcy = sc[1] - dp(170) - dp(32);
        int hcx = headLp.x + headLp.width / 2, hcy = headLp.y + headLp.height / 2;
        double d = Math.hypot(tcx - hcx, tcy - hcy);
        boolean near = d < dp(95);
        if (near) {
            headLp.x = tcx - headLp.width / 2;
            headLp.y = tcy - headLp.height / 2;
            try { wm.updateViewLayout(head, headLp); } catch (Throwable t) { }
            if (!snapped) buzz();
        }
        snapped = near;
    }

    /** A firm "snap": strong pulse, short gap, softer pulse. */
    private static void buzz() {
        try {
            android.os.Vibrator v = (android.os.Vibrator) ctx.getSystemService(Context.VIBRATOR_SERVICE);
            if (v == null) return;
            if (Build.VERSION.SDK_INT >= 26) {
                long[] t = new long[]{0, 28, 35, 22};
                int[] a = new int[]{0, 255, 0, 140};
                v.vibrate(android.os.VibrationEffect.createWaveform(t, a, -1));
            } else {
                v.vibrate(new long[]{0, 28, 35, 22}, -1);
            }
        } catch (Throwable t) { }
    }

    // ---------------------------------------------------------------- the real chat in a pull-down window (BubbleActivity)

    public static void setPanel(android.app.Activity a, boolean open) {
        panelOpen = open;
        panelActivity = open ? a : null;
    }

    public static void markRead(String id) {
        for (Conv c : convs) if (c.id.equals(id)) c.unread = 0;
        selId = id;
        H.post(new Runnable() {
            public void run() { try { updateHead(); } catch (Throwable t) { } }
        });
    }

    /** JSON list of the chats the bubble holds: [{id,name,avatar,unread}]. */
    public static String state() {
        JSONArray arr = new JSONArray();
        try {
            for (Conv c : convs) {
                JSONObject o = new JSONObject();
                o.put("id", c.id);
                o.put("name", c.name);
                o.put("avatar", c.avatarUrl == null ? "" : c.avatarUrl);
                o.put("unread", c.unread);
                arr.put(o);
            }
        } catch (Throwable t) { }
        return arr.toString();
    }

    private static void closePanel() {
        try { if (panelActivity != null) panelActivity.finish(); } catch (Throwable t) { }
        panelOpen = false;
        panelActivity = null;
    }

    private static void openPanel() {
        removeCard();
        if (convs.isEmpty()) return;
        Conv pick = convs.get(0);
        for (Conv c : convs) if (c.unread > 0) { pick = c; break; }
        selId = pick.id;
        pick.unread = 0;
        updateHead();
        try {
            ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                    .edit().putString("flutter.bubble_open", pick.id).commit();
            Intent in = new Intent();
            in.setClassName(ctx.getPackageName(), "com.texgen.texgen.BubbleActivity");
            in.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION);
            in.putExtra("conv", pick.id);
            ctx.startActivity(in);
        } catch (Throwable t) { }
    }

    public static void openApp(String conv) {
        try {
            if (conv != null && conv.length() > 0 && !conv.startsWith("_")) {
                ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                        .edit().putString("flutter.pending_open", conv).commit();
            }
            Intent in = ctx.getPackageManager().getLaunchIntentForPackage(ctx.getPackageName());
            if (in != null) {
                in.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT);
                ctx.startActivity(in);
            }
        } catch (Throwable t) { }
        hide(ctx);
    }
}
