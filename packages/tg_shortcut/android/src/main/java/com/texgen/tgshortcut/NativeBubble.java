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
        String id, name;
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
    private static LinearLayout panel;
    private static TextView badge;
    private static ImageView headImg;
    private static WindowManager.LayoutParams headLp, panelLp;
    private static LinearLayout tabsRow, msgList;
    private static ScrollView msgScroll;
    private static EditText input;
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
                            final String url, final String anon, final String token, final String uid) {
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
                    boolean seen = panel != null && selId.equals(cv.id);
                    if (!seen) cv.unread++;
                    ensureHead();
                    updateHead();
                    if (panel != null) refreshPanel();
                    else showCard(cv, m.text);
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
            public void onClick(View v) { removeCard(); showPanel(); }
        });
        boolean right = headLp.x + headLp.width / 2 > s[0] / 2;
        int x = right ? headLp.x - w - dp(6) : headLp.x + headLp.width + dp(6);
        if (x < 0) x = 0;
        WindowManager.LayoutParams p = lp(w, WindowManager.LayoutParams.WRAP_CONTENT, x, headLp.y + dp(4), false);
        try { wm.addView(card, p); } catch (Throwable e) { card = null; return; }
        H.postDelayed(hideCard, 6000);
    }

    // ---------------------------------------------------------------- the pull-down panel

    private static void removePanel() {
        try {
            if (input != null) {
                android.view.inputmethod.InputMethodManager im =
                        (android.view.inputmethod.InputMethodManager) ctx.getSystemService(Context.INPUT_METHOD_SERVICE);
                im.hideSoftInputFromWindow(input.getWindowToken(), 0);
            }
        } catch (Throwable t) { }
        try { if (panel != null) wm.removeView(panel); } catch (Throwable t) { }
        panel = null;
        tabsRow = null;
        msgList = null;
        msgScroll = null;
        input = null;
        updateHead();
    }

    private static Conv selected() {
        for (Conv c : convs) if (c.id.equals(selId)) return c;
        return convs.isEmpty() ? null : convs.get(0);
    }

    private static void openApp(Conv c) {
        try {
            if (c != null && !c.id.startsWith("_")) {
                ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                        .edit().putString("flutter.pending_open", c.id).commit();
            }
            Intent in = ctx.getPackageManager().getLaunchIntentForPackage(ctx.getPackageName());
            if (in != null) {
                in.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT);
                ctx.startActivity(in);
            }
        } catch (Throwable t) { }
        hide(ctx);
    }

    private static TextView iconBtn(String s, int sizeSp) {
        TextView t = new TextView(ctx);
        t.setText(s);
        t.setTextColor(Color.WHITE);
        t.setTextSize(sizeSp);
        t.setGravity(Gravity.CENTER);
        t.setPadding(dp(10), dp(6), dp(10), dp(6));
        return t;
    }

    private static void showPanel() {
        removeCard();
        if (panel != null) return;
        if (convs.isEmpty()) return;
        // open the chat that has unread messages first (newest), else the newest chat
        Conv pick = convs.get(0);
        for (Conv c : convs) if (c.unread > 0) { pick = c; break; }
        selId = pick.id;
        pick.unread = 0;
        int[] s = screen();
        int w = s[0] - dp(16);
        panel = new LinearLayout(ctx);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setBackground(box(BG, 18, true));
        panel.setPadding(dp(8), dp(6), dp(8), dp(8));

        // header: conversation tabs + buttons (drag here to move the panel up/down)
        LinearLayout top = new LinearLayout(ctx);
        top.setOrientation(LinearLayout.HORIZONTAL);
        top.setGravity(Gravity.CENTER_VERTICAL);
        HorizontalScrollView hs = new HorizontalScrollView(ctx);
        hs.setHorizontalScrollBarEnabled(false);
        tabsRow = new LinearLayout(ctx);
        tabsRow.setOrientation(LinearLayout.HORIZONTAL);
        tabsRow.setGravity(Gravity.CENTER_VERTICAL);
        hs.addView(tabsRow);
        top.addView(hs, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        TextView open = iconBtn("↗", 20);
        open.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) { openApp(selected()); }
        });
        top.addView(open);
        TextView up = iconBtn("▲", 16);
        up.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) { removePanel(); }
        });
        top.addView(up);
        TextView x = iconBtn("✕", 18);
        x.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) { hide(ctx); }
        });
        top.addView(x);
        top.setOnTouchListener(new View.OnTouchListener() {
            float dy, sy;
            boolean drag;
            public boolean onTouch(View v, MotionEvent e) {
                switch (e.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        sy = e.getRawY(); dy = panelLp.y - sy; drag = false;
                        return true; // only reached on empty header space; buttons / tabs take their own taps
                    case MotionEvent.ACTION_MOVE:
                        if (Math.abs(e.getRawY() - sy) > dp(10)) drag = true;
                        if (drag) {
                            int[] sc = screen();
                            panelLp.y = (int) Math.max(statusBar(), Math.min(sc[1] / 2, e.getRawY() + dy));
                            try { wm.updateViewLayout(panel, panelLp); } catch (Throwable t) { }
                            return true;
                        }
                        return false;
                }
                return false;
            }
        });
        panel.addView(top);

        msgList = new LinearLayout(ctx);
        msgList.setOrientation(LinearLayout.VERTICAL);
        msgScroll = new ScrollView(ctx);
        msgScroll.addView(msgList);
        panel.addView(msgScroll, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, (int) (s[1] * 0.34f)));

        // reply row
        LinearLayout bar = new LinearLayout(ctx);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        input = new EditText(ctx);
        input.setHint("Reply…");
        input.setHintTextColor(Color.parseColor("#6B7F95"));
        input.setTextColor(Color.WHITE);
        input.setTextSize(14);
        input.setMaxLines(3);
        input.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        input.setBackground(box(Color.parseColor("#162033"), 20, false));
        input.setPadding(dp(14), dp(8), dp(14), dp(8));
        bar.addView(input, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        TextView send = iconBtn("➤", 22);
        send.setTextColor(CYAN);
        send.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) {
                String t = input.getText().toString().trim();
                if (t.length() == 0) return;
                input.setText("");
                sendReply(selected(), t);
            }
        });
        bar.addView(send);
        LinearLayout.LayoutParams bl = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        bl.topMargin = dp(6);
        panel.addView(bar, bl);

        panelLp = lp(w, WindowManager.LayoutParams.WRAP_CONTENT, dp(8), statusBar() + dp(6), true);
        panel.setOnTouchListener(new View.OnTouchListener() {
            public boolean onTouch(View v, MotionEvent e) {
                if (e.getAction() == MotionEvent.ACTION_OUTSIDE) { removePanel(); return true; }
                return false;
            }
        });
        try { wm.addView(panel, panelLp); } catch (Throwable e) { panel = null; return; }
        refreshPanel();
        updateHead();
    }

    private static void refreshPanel() {
        if (panel == null || tabsRow == null) return;
        Conv sel = selected();
        if (sel == null) { removePanel(); return; }
        selId = sel.id;
        sel.unread = 0;
        // tabs
        tabsRow.removeAllViews();
        for (final Conv c : convs) {
            FrameLayout cell = new FrameLayout(ctx);
            boolean on = c == sel;
            int sz = on ? 46 : 40;
            cell.addView(avatarView(c, sz, on), new FrameLayout.LayoutParams(dp(sz), dp(sz)));
            if (c.unread > 0) {
                TextView b = new TextView(ctx);
                b.setText(String.valueOf(c.unread));
                b.setTextColor(Color.WHITE);
                b.setTextSize(10);
                b.setTypeface(Typeface.DEFAULT_BOLD);
                b.setGravity(Gravity.CENTER);
                GradientDrawable bd = new GradientDrawable();
                bd.setShape(GradientDrawable.OVAL);
                bd.setColor(RED);
                b.setBackground(bd);
                FrameLayout.LayoutParams bp = new FrameLayout.LayoutParams(dp(18), dp(18));
                bp.gravity = Gravity.TOP | Gravity.END;
                cell.addView(b, bp);
            }
            cell.setOnClickListener(new View.OnClickListener() {
                public void onClick(View v) {
                    selId = c.id;
                    c.unread = 0;
                    refreshPanel();
                    updateHead();
                }
            });
            LinearLayout.LayoutParams cl = new LinearLayout.LayoutParams(dp(on ? 46 : 40), dp(on ? 46 : 40));
            cl.rightMargin = dp(8);
            tabsRow.addView(cell, cl);
        }
        // messages
        msgList.removeAllViews();
        TextView title = new TextView(ctx);
        title.setText(sel.name);
        title.setTextColor(CYAN);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setTextSize(14);
        title.setPadding(dp(4), dp(8), 0, dp(4));
        msgList.addView(title);
        for (Msg m : sel.msgs) {
            TextView t = new TextView(ctx);
            t.setText(m.state.length() > 0 ? m.text + "  (" + m.state + ")" : m.text);
            t.setTextSize(14);
            t.setPadding(dp(12), dp(7), dp(12), dp(7));
            t.setMaxWidth((int) (screen()[0] * 0.68f));
            if (m.mine) {
                t.setTextColor(Color.parseColor("#001018"));
                t.setBackground(box(CYAN, 16, false));
            } else {
                t.setTextColor(Color.WHITE);
                t.setBackground(box(Color.parseColor("#1B2A40"), 16, false));
            }
            LinearLayout.LayoutParams lpm = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
            lpm.gravity = m.mine ? Gravity.END : Gravity.START;
            lpm.topMargin = dp(3);
            msgList.addView(t, lpm);
        }
        msgScroll.post(new Runnable() {
            public void run() { if (msgScroll != null) msgScroll.fullScroll(View.FOCUS_DOWN); }
        });
    }

    // ---------------------------------------------------------------- replying from the panel

    private static void sendReply(final Conv c, final String text) {
        if (c == null) return;
        final Msg m = new Msg();
        m.text = text;
        m.mine = true;
        m.state = "sending";
        c.msgs.add(m);
        refreshPanel();
        if (c.id.startsWith("_") || authUid.length() == 0) {
            m.state = "open app";
            refreshPanel();
            return;
        }
        final String mid = UUID.randomUUID().toString();
        final Context app = ctx;
        new Thread(new Runnable() {
            public void run() {
                boolean ok = false;
                try {
                    JSONObject o = new JSONObject();
                    o.put("id", mid);
                    o.put("conversation_id", c.id);
                    o.put("sender_id", authUid);
                    o.put("kind", "text");
                    o.put("body", text);
                    ok = post(authUrl + "/rest/v1/messages", o.toString(), "return=minimal");
                    if (ok) {
                        JSONObject p = new JSONObject();
                        p.put("message_id", mid);
                        post(authUrl + "/functions/v1/send-push", p.toString(), null);
                    }
                } catch (Throwable t) { ok = false; }
                if (!ok) queueForApp(app, mid, c.id, text);
                final boolean sent = ok;
                H.post(new Runnable() {
                    public void run() {
                        m.state = sent ? "" : "queued";
                        if (panel != null) refreshPanel();
                    }
                });
            }
        }).start();
    }

    private static boolean post(String url, String body, String prefer) {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL(url).openConnection();
            con.setRequestMethod("POST");
            con.setConnectTimeout(8000);
            con.setReadTimeout(10000);
            con.setDoOutput(true);
            con.setRequestProperty("Content-Type", "application/json");
            con.setRequestProperty("apikey", authAnon);
            con.setRequestProperty("Authorization", "Bearer " + authToken);
            if (prefer != null) con.setRequestProperty("Prefer", prefer);
            OutputStream os = con.getOutputStream();
            os.write(body.getBytes("UTF-8"));
            os.close();
            int code = con.getResponseCode();
            return code >= 200 && code < 300;
        } catch (Throwable t) {
            return false;
        } finally {
            if (con != null) con.disconnect();
        }
    }

    /** Could not send now: leave it in the app's own outbox, which sends it as soon as the app runs. */
    private static void queueForApp(Context app, String id, String conv, String text) {
        try {
            SharedPreferences fp = app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE);
            String raw = fp.getString("flutter.outbox", null);
            JSONArray arr = raw == null ? new JSONArray() : new JSONArray(raw);
            JSONObject o = new JSONObject();
            o.put("id", id);
            o.put("conversation_id", conv);
            o.put("sender_id", authUid);
            o.put("kind", "text");
            o.put("body", text);
            arr.put(o);
            fp.edit().putString("flutter.outbox", arr.toString()).commit();
        } catch (Throwable t) { }
    }
}
