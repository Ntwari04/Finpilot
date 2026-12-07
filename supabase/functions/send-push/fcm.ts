// Pure helpers for the push sender: no network, no Deno APIs, so they are tested with `node --test`.

export interface Delivery {
  delivery_id: string;
  token: string;
  platform: string;
  notification_id: string;
  kind: string;
  entity_type: string;
  entity_id: string;
  title: string;
  body: string;
  attempt: number;
}

export type Outcome = { outcome: 'sent' | 'failed' | 'invalid_token'; error?: string };

/** The FCM HTTP v1 message. Text comes from the database (generic by design); the data lets the app open the reminder. */
export function buildFcmMessage(d: Delivery) {
  return {
    message: {
      token: d.token,
      notification: { title: d.title, body: d.body },
      data: {
        notification_id: d.notification_id,
        kind: d.kind,
        entity_type: d.entity_type,
        entity_id: d.entity_id,
      },
      android: { priority: 'HIGH', notification: { channel_id: 'reminders' } },
      // Apple delivery goes through APNs: send now (priority 10) with the default sound. Same generic text as Android.
      apns: { headers: { 'apns-priority': '10' }, payload: { aps: { sound: 'default' } } },
    },
  };
}

/** Maps an FCM response to what the database should record. Never includes the token in the error text. */
export function classifyFcmResponse(status: number, json: unknown): Outcome {
  if (status >= 200 && status < 300) return { outcome: 'sent' };
  const err = (json as { error?: { status?: string; message?: string; details?: { errorCode?: string }[] } } | null)?.error;
  const codes = (err?.details ?? []).map((x) => x.errorCode);
  const message = String(err?.message ?? '');
  if (
    status === 404 || codes.includes('UNREGISTERED') ||
    (status === 400 && err?.status === 'INVALID_ARGUMENT' && /registration token/i.test(message))
  ) {
    return { outcome: 'invalid_token', error: `FCM ${status} ${codes.join(',') || err?.status || 'invalid token'}` };
  }
  return { outcome: 'failed', error: `FCM ${status} ${codes.join(',') || err?.status || 'error'}`.slice(0, 200) };
}

export function base64url(input: Uint8Array | string): string {
  const bytes = typeof input === 'string' ? new TextEncoder().encode(input) : input;
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function pemToDer(pem: string): Uint8Array {
  const b64 = pem.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, '').replace(/\s+/g, '');
  const bin = atob(b64);
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

export interface ServiceAccount {
  client_email: string;
  private_key: string;
  project_id: string;
}

/** A signed JWT (RS256) asking Google for an access token that can send FCM messages. */
export async function signServiceAccountJwt(sa: ServiceAccount, nowSeconds: number): Promise<string> {
  const header = base64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claims = base64url(JSON.stringify({
    iss: sa.client_email,
    scope: 'https://www.googleapis.com/auth/firebase.messaging',
    aud: 'https://oauth2.googleapis.com/token',
    iat: nowSeconds,
    exp: nowSeconds + 3600,
  }));
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(sa.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = new Uint8Array(await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(`${header}.${claims}`)));
  return `${header}.${claims}.${base64url(sig)}`;
}

/** Constant-time string comparison for the shared secret. */
export function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
