import { createClient } from "npm:@supabase/supabase-js@2";

// Sends due message reminders (called every minute by pg_cron).
// Secret needed: FCM_SERVICE_ACCOUNT = the full Firebase service-account JSON.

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
  const jwt = `${header}.${claims}.${b64url(sig)}`;
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: jwt }),
  });
  const json = await res.json();
  if (!json.access_token) throw new Error("FCM auth failed");
  return json.access_token;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    // stories live 24 hours: delete expired rows and their files to save storage
    const cutoff = new Date(Date.now() - 24 * 3600 * 1000).toISOString();
    const { data: old } = await admin.from("stories").select("id,media_path").lt("created_at", cutoff).limit(200);
    if (old?.length) {
      await admin.storage.from("stories").remove(old.map((o) => o.media_path));
      await admin.from("stories").delete().in("id", old.map((o) => o.id));
    }

    const { data: due } = await admin.from("reminders").select("*")
      .eq("sent", false).lte("remind_at", new Date().toISOString()).limit(100);
    if (!due?.length) return new Response("none", { headers: cors });
    const saRaw = Deno.env.get("FCM_SERVICE_ACCOUNT");
    if (!saRaw) return new Response("FCM_SERVICE_ACCOUNT secret missing", { status: 500, headers: cors });
    const sa = JSON.parse(saRaw);
    const access = await fcmAccessToken(sa);
    for (const rem of due) {
      await admin.from("reminders").update({ sent: true }).eq("id", rem.id);
      const { data: tokens } = await admin.from("device_tokens").select("token").eq("user_id", rem.user_id);
      for (const { token } of tokens ?? []) {
        const r = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
          method: "POST",
          headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json" },
          body: JSON.stringify({
            message: {
              token,
              data: { conversation_id: rem.conversation_id, title: "⏰ Reminder", body: String(rem.preview).slice(0, 200), avatar: "" },
              android: { priority: "HIGH" },
            },
          }),
        });
        if (r.status === 404) await admin.from("device_tokens").delete().eq("token", token);
      }
    }
    return new Response("done", { headers: cors });
  } catch (e) {
    return new Response(String(e), { status: 500, headers: cors });
  }
});
