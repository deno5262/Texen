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
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;

/** Chat bubble drawn directly with WindowManager (no Flutter view): draggable head, message card, pull-down panel. */
public class NativeBubble {
    static class Item {
        String name, text, conv;
        Bitmap avatar;
    }

    private static final Handler H = new Handler(Looper.getMainLooper());
    private static final List<Item> items = new ArrayList<>();
    private static WindowManager wm;
    private static Context ctx;
    private static FrameLayout head, card, panel;
    private static TextView badge;
    private static ImageView headImg;
    private static WindowManager.LayoutParams headLp;
    private static Runnable hideCard = new Runnable() {
        public void run() { removeCard(); }
    };

    private static final int CYAN = Color.parseColor("#00E5FF");
    private static final int BG = Color.parseColor("#0B1220");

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

    private static WindowManager.LayoutParams lp(int w, int h, int x, int y, boolean outside) {
        int flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS;
        if (outside) flags |= WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH;
        WindowManager.LayoutParams p = new WindowManager.LayoutParams(w, h, type(), flags, PixelFormat.TRANSLUCENT);
        p.gravity = Gravity.TOP | Gravity.START;
        p.x = x;
        p.y = y;
        return p;
    }

    public static boolean canDraw(Context c) {
        return Build.VERSION.SDK_INT < 23 || Settings.canDrawOverlays(c);
    }

    public static void show(final Context c, final String name, final String text, final byte[] icon, final String conv) {
        H.post(new Runnable() {
            public void run() {
                try {
                    ctx = c.getApplicationContext();
                    if (!canDraw(ctx)) return;
                    wm = (WindowManager) ctx.getSystemService(Context.WINDOW_SERVICE);
                    Item it = new Item();
                    it.name = name == null ? "" : name;
                    it.text = text == null ? "" : text;
                    it.conv = conv == null ? "" : conv;
                    if (icon != null && icon.length > 0) {
                        try { it.avatar = BitmapFactory.decodeByteArray(icon, 0, icon.length); } catch (Throwable t) { }
                    }
                    // newest first, one entry per chat
                    for (int i = items.size() - 1; i >= 0; i--) {
                        if (it.conv.length() > 0 && it.conv.equals(items.get(i).conv)) items.remove(i);
                    }
                    items.add(0, it);
                    while (items.size() > 8) items.remove(items.size() - 1);
                    ensureHead();
                    updateHead();
                    if (panel == null) showCard(it);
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
                    removePanel();
                    if (head != null) { wm.removeView(head); head = null; }
                    items.clear();
                } catch (Throwable t) { }
            }
        });
    }

    private static SharedPreferences sp() {
        return ctx.getSharedPreferences("tg_bubble", Context.MODE_PRIVATE);
    }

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
        FrameLayout.LayoutParams ip = new FrameLayout.LayoutParams(size, size);
        head.addView(headImg, ip);
        headImg.setPadding(pad, pad, pad, pad);

        badge = new TextView(ctx);
        badge.setTextColor(Color.WHITE);
        badge.setTextSize(11);
        badge.setTypeface(Typeface.DEFAULT_BOLD);
        badge.setGravity(Gravity.CENTER);
        GradientDrawable bd = new GradientDrawable();
        bd.setShape(GradientDrawable.OVAL);
        bd.setColor(Color.parseColor("#FF3B5C"));
        badge.setBackground(bd);
        FrameLayout.LayoutParams bp = new FrameLayout.LayoutParams(dp(20), dp(20));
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
                            try { wm.updateViewLayout(head, headLp); } catch (Throwable t) { }
                            if (card != null) removeCard();
                        }
                        return true;
                    case MotionEvent.ACTION_UP:
                        if (moved) {
                            sp().edit().putInt("x", headLp.x).putInt("y", headLp.y).apply();
                        } else {
                            if (panel != null) removePanel(); else showPanel();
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

    private static void updateHead() {
        if (head == null || items.isEmpty()) return;
        Item it = items.get(0);
        if (it.avatar != null) headImg.setImageBitmap(it.avatar);
        else headImg.setImageDrawable(letter(it.name));
        badge.setText(String.valueOf(items.size()));
        badge.setVisibility(items.size() > 1 ? View.VISIBLE : View.GONE);
    }

    private static android.graphics.drawable.Drawable letter(String name) {
        final String l = name.length() > 0 ? name.substring(0, 1).toUpperCase() : "?";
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

    private static GradientDrawable box() {
        GradientDrawable g = new GradientDrawable();
        g.setColor(BG);
        g.setCornerRadius(dp(16));
        g.setStroke(dp(1), CYAN);
        return g;
    }

    private static void removeCard() {
        H.removeCallbacks(hideCard);
        try { if (card != null) wm.removeView(card); } catch (Throwable t) { }
        card = null;
    }

    private static void showCard(Item it) {
        removeCard();
        int[] s = screen();
        int w = Math.min(dp(250), s[0] - headLp.width - dp(16));
        card = new FrameLayout(ctx);
        card.setBackground(box());
        LinearLayout col = new LinearLayout(ctx);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setPadding(dp(12), dp(8), dp(12), dp(8));
        TextView n = new TextView(ctx);
        n.setText(it.name);
        n.setTextColor(CYAN);
        n.setTypeface(Typeface.DEFAULT_BOLD);
        n.setTextSize(13);
        n.setSingleLine(true);
        TextView t = new TextView(ctx);
        t.setText(it.text);
        t.setTextColor(Color.WHITE);
        t.setTextSize(13);
        t.setMaxLines(2);
        t.setEllipsize(android.text.TextUtils.TruncateAt.END);
        col.addView(n);
        col.addView(t);
        card.addView(col);
        card.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) { removeCard(); showPanel(); }
        });
        boolean right = headLp.x + headLp.width / 2 > s[0] / 2;
        int x = right ? headLp.x - w - dp(6) : headLp.x + headLp.width + dp(6);
        if (x < 0) x = 0;
        WindowManager.LayoutParams p = lp(w, WindowManager.LayoutParams.WRAP_CONTENT, x, headLp.y + dp(4), false);
        try { wm.addView(card, p); } catch (Throwable e) { card = null; return; }
        H.postDelayed(hideCard, 6000);
    }

    private static void removePanel() {
        try { if (panel != null) wm.removeView(panel); } catch (Throwable t) { }
        panel = null;
    }

    private static void open(Item it) {
        try {
            if (it.conv.length() > 0) {
                ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                        .edit().putString("flutter.pending_open", it.conv).commit();
            }
            Intent in = ctx.getPackageManager().getLaunchIntentForPackage(ctx.getPackageName());
            if (in != null) {
                in.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT);
                ctx.startActivity(in);
            }
        } catch (Throwable t) { }
        items.remove(it);
        removePanel();
        if (items.isEmpty()) hide(ctx); else updateHead();
    }

    private static void showPanel() {
        removeCard();
        removePanel();
        int[] s = screen();
        int w = s[0] - dp(20);
        panel = new FrameLayout(ctx) {
            @Override
            public boolean onTouchEvent(MotionEvent e) { return super.onTouchEvent(e); }
        };
        panel.setBackground(box());
        LinearLayout col = new LinearLayout(ctx);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setPadding(dp(12), dp(10), dp(12), dp(10));

        LinearLayout top = new LinearLayout(ctx);
        top.setOrientation(LinearLayout.HORIZONTAL);
        top.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = new TextView(ctx);
        title.setText("TextGen");
        title.setTextColor(CYAN);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setTextSize(16);
        top.addView(title, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        TextView x = new TextView(ctx);
        x.setText("✕  ");
        x.setTextColor(Color.WHITE);
        x.setTextSize(18);
        x.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) { hide(ctx); }
        });
        top.addView(x);
        TextView up = new TextView(ctx);
        up.setText("▲");
        up.setTextColor(Color.WHITE);
        up.setTextSize(16);
        up.setPadding(dp(8), 0, dp(4), 0);
        up.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) { removePanel(); }
        });
        top.addView(up);
        col.addView(top);

        LinearLayout list = new LinearLayout(ctx);
        list.setOrientation(LinearLayout.VERTICAL);
        for (final Item it : new ArrayList<>(items)) {
            LinearLayout row = new LinearLayout(ctx);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(0, dp(8), 0, dp(8));
            ImageView av = new ImageView(ctx);
            av.setScaleType(ImageView.ScaleType.CENTER_CROP);
            GradientDrawable ring = new GradientDrawable();
            ring.setShape(GradientDrawable.OVAL);
            ring.setColor(BG);
            ring.setStroke(dp(1.5f), CYAN);
            av.setBackground(ring);
            av.setClipToOutline(true);
            if (it.avatar != null) av.setImageBitmap(it.avatar); else av.setImageDrawable(letter(it.name));
            row.addView(av, new LinearLayout.LayoutParams(dp(44), dp(44)));
            LinearLayout tx = new LinearLayout(ctx);
            tx.setOrientation(LinearLayout.VERTICAL);
            tx.setPadding(dp(10), 0, 0, 0);
            TextView n = new TextView(ctx);
            n.setText(it.name);
            n.setTextColor(Color.WHITE);
            n.setTypeface(Typeface.DEFAULT_BOLD);
            n.setTextSize(14);
            n.setSingleLine(true);
            TextView m = new TextView(ctx);
            m.setText(it.text);
            m.setTextColor(Color.parseColor("#9FB3C8"));
            m.setTextSize(13);
            m.setSingleLine(true);
            m.setEllipsize(android.text.TextUtils.TruncateAt.END);
            tx.addView(n);
            tx.addView(m);
            row.addView(tx, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
            row.setOnClickListener(new View.OnClickListener() {
                public void onClick(View v) { open(it); }
            });
            list.addView(row);
        }
        ScrollView sv = new ScrollView(ctx);
        sv.addView(list);
        col.addView(sv, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, Math.min(dp(60) * Math.max(items.size(), 1), (int) (s[1] * 0.5f))));
        panel.addView(col);

        WindowManager.LayoutParams p = lp(w, WindowManager.LayoutParams.WRAP_CONTENT, dp(10), statusBar() + dp(8), true);
        panel.setOnTouchListener(new View.OnTouchListener() {
            public boolean onTouch(View v, MotionEvent e) {
                if (e.getAction() == MotionEvent.ACTION_OUTSIDE) { removePanel(); return true; }
                return false;
            }
        });
        try { wm.addView(panel, p); } catch (Throwable e) { panel = null; }
    }
}
