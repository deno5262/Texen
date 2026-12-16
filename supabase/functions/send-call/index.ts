import { createClient } from "npm:@supabase/supabase-js@2";

// Wakes the other person's phone for an incoming call (Firebase FCM v1, data-only, high priority).
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function b64url(input: ArrayBuffer | string): string {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : new Uint8Array(input);
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function fcmAccessToken(sa: { client_email: string; private_key: string }): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = b64url(JSON.stringify({
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }));
  const pem = sa.private_key.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"],
  );
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${claims}`));
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: `${header}.${claims}.${b64url(sig)}`,
    }),
  });
  const json = await res.json();
  if (!json.access_token) throw new Error("FCM auth failed");
  return json.access_token;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const jwt = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
    const { data: u } = await admin.auth.getUser(jwt);
    if (!u?.user) return new Response("unauthorized", { status: 401, headers: cors });
    const me = u.user.id;

    const { to, call_id, video, conv_id, cancel } = await req.json();
    if (!to || !call_id) return new Response("bad request", { status: 400, headers: cors });

    // the two people must share a chat, and the callee must not have blocked the caller
    const { data: mine } = await admin.from("conversation_members").select("conversation_id").eq("user_id", me);
    const ids = (mine ?? []).map((m) => m.conversation_id);
    const { data: shared } = await admin.from("conversation_members")
      .select("conversation_id").eq("user_id", to).in("conversation_id", ids.length ? ids : ["00000000-0000-0000-0000-000000000000"]).limit(1);
    if (!shared?.length) return new Response("forbidden", { status: 403, headers: cors });
    const { data: bl } = await admin.from("user_blocks").select("blocked").eq("user_id", to).eq("target_id", me).maybeSingle();
    if (bl?.blocked) return new Response("blocked", { headers: cors });

    const { data: nk } = await admin.from("nicknames").select("nickname").eq("user_id", to).eq("target_id", me).maybeSingle();
    const { data: tokens } = await admin.from("device_tokens").select("token,v").eq("user_id", to);
    if (!tokens?.length) return new Response("no tokens", { headers: cors });
    const { data: p } = await admin.from("profiles").select("display_name,avatar_url").eq("id", me).single();

    const saRaw = Deno.env.get("FCM_SERVICE_ACCOUNT");
    if (!saRaw) return new Response("FCM_SERVICE_ACCOUNT secret missing", { status: 500, headers: cors });
    const sa = JSON.parse(saRaw);
    const access = await fcmAccessToken(sa);

    for (const { token, v } of tokens) {
      if ((v ?? 1) < 2) continue; // old app versions cannot ring
      const r = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
        method: "POST",
        headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          message: {
            token,
            data: cancel ? { type: "call_cancel", call_id: String(call_id) } : {
              type: "call",
              call_id: String(call_id),
              from_id: me,
              name: nk?.nickname ?? p?.display_name ?? "TextGen",
              avatar: p?.avatar_url ?? "",
              video: video ? "1" : "0",
              conv_id: String(conv_id ?? ""),
              ts: String(Date.now()),
            },
            android: { priority: "HIGH", ttl: "45s" },
          },
        }),
      });
      if (r.status === 404) await admin.from("device_tokens").delete().eq("token", token);
    }
    return new Response("sent", { headers: cors });
  } catch (e) {
    return new Response(String(e), { status: 500, headers: cors });
  }
});
