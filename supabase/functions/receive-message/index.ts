// receive-message: takes a money message forwarded by the person's iPhone (Shortcuts) and saves a PENDING item.
// Deploy with --no-verify-jwt: the caller is a shortcut, which proves who it is with the private key from the app
// (x-message-key). The message text is read in memory only: it is never stored or logged.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import { MAX_LENGTH, parseMessage } from './parse.ts';

const reply = (status: number, result: string) => Response.json({ result }, { status });

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return reply(405, 'post only');
  const key = req.headers.get('x-message-key') ?? '';
  if (!/^fpm_[0-9a-f]{64}$/.test(key)) return reply(401, 'bad key');
  if (Number(req.headers.get('content-length') ?? 0) > MAX_LENGTH * 6) return reply(413, 'too long');

  let text: unknown;
  try {
    text = (await req.json()).text;
  } catch (_) {
    return reply(400, 'send JSON with a text field');
  }
  if (typeof text !== 'string') return reply(400, 'send JSON with a text field');

  const parsed = parseMessage(text);
  // Says why nothing was saved, so the shortcut can show it while setting up.
  if ('ignored' in parsed) return reply(200, text.trim() === '' ? 'empty message' : `ignored: ${parsed.ignored}`);

  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, {
    auth: { persistSession: false },
  });
  const keyHash = await sha256Hex(key);
  let saved = 0, added = 0;
  for (const item of parsed.items) {
    const { data, error } = await db.rpc('submit_message_transaction', {
      p_key_hash: keyHash,
      p_source: item.source,
      p_amount: item.amount,
      p_direction: item.direction,
      p_counterparty: item.counterparty,
      p_detected_at: item.detectedAt,
      p_fingerprint: item.fingerprint,
    });
    if (error) {
      if (error.message.includes('UNKNOWN_KEY')) return reply(401, 'bad key');
      if (error.message.includes('FEATURE_DISABLED')) return reply(403, 'message capture is switched off');
      if (error.message.includes('TOO_MANY')) return reply(429, 'too many today');
      return reply(500, 'could not save');
    }
    if (data === 'saved') saved++;
    if (data === 'added') added++;
    if (item.balance !== undefined) {
      // Only used to tell the person about a difference, so a failure here does not lose the item.
      await db.rpc('set_message_balance', { p_key_hash: keyHash, p_fingerprint: item.fingerprint, p_balance: item.balance });
    }
  }
  if (saved > 0) return reply(200, added > 0 ? 'partly added, rest waiting for review' : 'saved for review');
  return reply(200, added > 0 ? 'added' : 'already received');
});
