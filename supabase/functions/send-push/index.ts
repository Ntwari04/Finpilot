// send-push: creates due reminders, claims pending deliveries, sends them through Firebase Cloud Messaging, and records
// the outcome. Run it on a schedule (every 5 minutes is enough: reminders are days-ahead, quiet hours move push_after).
//
// Secrets (supabase secrets set ...):
//   FCM_SERVICE_ACCOUNT  the Firebase service-account JSON (Project settings > Service accounts)
//   SEND_PUSH_SECRET     a long random string; the scheduler sends it in the x-send-push-secret header
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided by the platform. Deploy with --no-verify-jwt (the scheduler
// authenticates with the shared secret, not a user token). The function never logs tokens, titles or bodies.
//
// STATUS: written and unit-tested for its logic (fcm.test.ts); NOT yet run against a real Firebase project.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import { buildFcmMessage, classifyFcmResponse, type Delivery, type Outcome, safeEqual, type ServiceAccount, signServiceAccountJwt } from './fcm.ts';

const BATCH = 50;

async function accessToken(sa: ServiceAccount): Promise<string> {
  const jwt = await signServiceAccountJwt(sa, Math.floor(Date.now() / 1000));
  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: jwt }),
  });
  if (!res.ok) throw new Error(`token exchange failed: ${res.status}`);
  return (await res.json()).access_token as string;
}

Deno.serve(async (req) => {
  const expected = Deno.env.get('SEND_PUSH_SECRET') ?? '';
  const given = req.headers.get('x-send-push-secret') ?? '';
  if (expected.length < 24 || !safeEqual(given, expected)) {
    return new Response('forbidden', { status: 403 });
  }

  const saJson = Deno.env.get('FCM_SERVICE_ACCOUNT');
  if (!saJson) return new Response('FCM_SERVICE_ACCOUNT is not set', { status: 500 });
  const sa = JSON.parse(saJson) as ServiceAccount;

  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, {
    auth: { persistSession: false },
  });

  const created = await db.rpc('generate_all_notifications');
  if (created.error) return new Response('generate failed', { status: 500 });

  const claimed = await db.rpc('claim_push_deliveries', { p_limit: BATCH });
  if (claimed.error) return new Response('claim failed', { status: 500 });
  const deliveries = (claimed.data ?? []) as Delivery[];

  let sent = 0, failed = 0, invalid = 0;
  if (deliveries.length > 0) {
    let bearer: string;
    try {
      bearer = await accessToken(sa);
    } catch (_) {
      // Leave the claims; they are retried after the pause. Nothing is marked sent.
      for (const d of deliveries) await db.rpc('complete_push_delivery', { p_delivery_id: d.delivery_id, p_outcome: 'failed', p_error: 'no access token' });
      return Response.json({ created: created.data, claimed: deliveries.length, sent: 0, failed: deliveries.length, invalid: 0 });
    }
    for (const d of deliveries) {
      let result: Outcome;
      try {
        const res = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
          method: 'POST',
          headers: { authorization: `Bearer ${bearer}`, 'content-type': 'application/json' },
          body: JSON.stringify(buildFcmMessage(d)),
        });
        let json: unknown = null;
        try { json = await res.json(); } catch (_) { /* no body */ }
        result = classifyFcmResponse(res.status, json);
      } catch (_) {
        result = { outcome: 'failed', error: 'network error' };
      }
      await db.rpc('complete_push_delivery', { p_delivery_id: d.delivery_id, p_outcome: result.outcome, p_error: result.error ?? null });
      if (result.outcome === 'sent') sent++; else if (result.outcome === 'invalid_token') invalid++; else failed++;
    }
  }
  return Response.json({ created: created.data, claimed: deliveries.length, sent, failed, invalid });
});
