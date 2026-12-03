const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-circle-webhook-secret",
};

type Webhook = {
  type?: string;
  record?: {
    id?: string;
    recipient_id?: string;
    actor_id?: string;
    kind?: string;
    request_id?: string;
  };
};

const encodeBase64Url = (bytes: Uint8Array) =>
  btoa(String.fromCharCode(...bytes))
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replaceAll("=", "");

async function googleAccessToken(serviceAccount: {
  client_email: string;
  private_key: string;
  token_uri?: string;
}) {
  const now = Math.floor(Date.now() / 1000);
  const header = encodeBase64Url(new TextEncoder().encode(JSON.stringify({ alg: "RS256", typ: "JWT" })));
  const claim = encodeBase64Url(new TextEncoder().encode(JSON.stringify({
    iss: serviceAccount.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: serviceAccount.token_uri ?? "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  })));
  const unsigned = `${header}.${claim}`;
  const pem = serviceAccount.private_key
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replaceAll(/\s/g, "");
  const keyBytes = Uint8Array.from(atob(pem), (char) => char.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", keyBytes, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"],
  );
  const signature = new Uint8Array(await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned),
  ));
  const jwt = `${unsigned}.${encodeBase64Url(signature)}`;
  const response = await fetch(serviceAccount.token_uri ?? "https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: jwt }),
  });
  if (!response.ok) throw new Error(`Google OAuth failed (${response.status})`);
  return (await response.json()).access_token as string;
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return new Response("Method not allowed", { status: 405 });

  const expectedSecret = Deno.env.get("CIRCLE_WEBHOOK_SECRET");
  if (!expectedSecret || request.headers.get("x-circle-webhook-secret") !== expectedSecret) {
    return new Response("Unauthorized", { status: 401 });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const serviceAccountJson = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  if (!supabaseUrl || !serviceKey || !serviceAccountJson) {
    return new Response("Push service is not configured", { status: 503 });
  }

  let stage = "parse_webhook";
  try {
    const payload = await request.json() as Webhook;
    const record = payload.record;
    if (payload.type !== "INSERT" || !record?.recipient_id || !record.actor_id || !record.kind) {
      return new Response("Ignored", { status: 200 });
    }

    const restHeaders = { apikey: serviceKey, authorization: `Bearer ${serviceKey}` };
    console.log("Circle push event received", { kind: record.kind });
    stage = "recipient_lookup";
    const [tokenResponse, profileResponse] = await Promise.all([
      fetch(`${supabaseUrl}/rest/v1/circle_push_tokens?user_id=eq.${record.recipient_id}&select=installation_id`, { headers: restHeaders }),
      fetch(`${supabaseUrl}/rest/v1/circle_profiles?user_id=eq.${record.actor_id}&select=display_name,username`, { headers: restHeaders }),
    ]);
    if (!tokenResponse.ok || !profileResponse.ok) {
      console.error("Circle push recipient lookup rejected", {
        tokenStatus: tokenResponse.status,
        profileStatus: profileResponse.status,
      });
      return new Response("Could not load Circle push recipient data", { status: 502 });
    }
    const installations = await tokenResponse.json() as { installation_id: string }[];
    const profiles = await profileResponse.json() as { display_name?: string; username?: string }[];
    console.log("Circle push recipients resolved", {
      registeredDeviceCount: installations.length,
      actorProfileFound: profiles.length > 0,
    });
    const actor = profiles[0]?.display_name || (profiles[0]?.username ? `@${profiles[0].username}` : "A Circle member");
    const messages: Record<string, [string, string]> = {
      friend_request: ["Circle request", `${actor} sent you a Circle request`],
      request_accepted: ["Request accepted", `${actor} accepted your Circle request`],
      request_declined: ["Request declined", `${actor} declined your Circle request`],
    };
    const [title, body] = messages[record.kind] ?? ["Circle update", `${actor} updated a Circle request`];
    if (installations.length === 0) return new Response("No registered devices", { status: 200 });
    const serviceAccount = JSON.parse(serviceAccountJson);
    stage = "firebase_oauth";
    const bearer = await googleAccessToken(serviceAccount);
    const endpoint = `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`;
    stage = "fcm_send";
    const results = await Promise.all(installations.map(async ({ installation_id }) => {
      const sent = await fetch(endpoint, {
        method: "POST",
        headers: { authorization: `Bearer ${bearer}`, "content-type": "application/json" },
        body: JSON.stringify({ message: {
          fid: installation_id,
          notification: { title, body },
          data: {
            kind: record.kind,
            request_id: record.request_id ?? "",
            notification_id: record.id ?? "",
            route: "/circle/requests",
          },
          android: {
            priority: "high",
            notification: { icon: "dimi_small_status_icon", sound: "default" },
          },
          apns: { headers: { "apns-priority": "10" }, payload: { aps: { sound: "default" } } },
        } }),
      });
      const responseBody = sent.ok ? "" : await sent.clone().text();
      if (!sent.ok) {
        console.error("FCM rejected Circle push", {
          status: sent.status,
          unregistered: sent.status === 404 || responseBody.includes("UNREGISTERED"),
        });
      }
      if (sent.status === 404 || responseBody.includes("UNREGISTERED")) {
        await fetch(`${supabaseUrl}/rest/v1/circle_push_tokens?installation_id=eq.${encodeURIComponent(installation_id)}`, {
          method: "DELETE", headers: { ...restHeaders, Prefer: "return=minimal" },
        });
      }
      return sent.ok;
    }));
    const sentCount = results.filter(Boolean).length;
    console.log("Circle push send completed", { sentCount, targetCount: results.length });
    return Response.json({ sent: sentCount, total: results.length });
  } catch (error) {
    console.error("Circle push delivery failed", {
      stage,
      errorType: error instanceof Error ? error.name : "UnknownError",
    });
    return new Response("Circle push delivery failed", { status: 500 });
  }
});
