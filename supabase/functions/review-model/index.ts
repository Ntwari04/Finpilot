// review-model: optional friendlier wording for the weekly review. The database already wrote the findings; this only
// offers the same findings in smoother sentences, and only if every sentence passes the checks in review.ts. If the model
// is unavailable, not configured, or says anything unsupported, the answer is { source: 'rules' } and the app keeps showing
// the database's own sentences. It changes nothing in the database (the review is not stored).
//
// Secrets (supabase secrets set ...):
//   OPENAI_API_KEY   server-side only; never sent to the app
//   OPENAI_MODEL     optional, defaults to a small model
// SUPABASE_URL and SUPABASE_ANON_KEY are provided by the platform. Deploy WITH JWT verification (the default): the caller
// is the signed-in person, and the review is read under their own identity, so row security applies.
// Request: POST { "week_start": "YYYY-MM-DD" } (optional). Nothing is logged except status codes.
//
// STATUS: written; the logic is unit-tested with a fake provider (review.test.ts); NOT yet run against OpenAI.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import { type Finding, narrate, type Provider } from './review.ts';

const openai: Provider = async ({ system, user }) => {
  const key = Deno.env.get('OPENAI_API_KEY');
  if (!key) throw new Error('not configured');
  const res = await fetch('https://api.openai.com/v1/chat/completions', {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: `Bearer ${key}` },
    body: JSON.stringify({
      model: Deno.env.get('OPENAI_MODEL') ?? 'gpt-4o-mini',
      temperature: 0,
      response_format: { type: 'json_object' },
      messages: [{ role: 'system', content: system }, { role: 'user', content: user }],
    }),
    signal: AbortSignal.timeout(15000),
  });
  if (!res.ok) throw new Error(`provider status ${res.status}`);
  const body = await res.json();
  return String(body.choices?.[0]?.message?.content ?? '');
};

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('method not allowed', { status: 405 });
  const auth = req.headers.get('authorization') ?? '';
  if (!auth.toLowerCase().startsWith('bearer ')) return new Response('unauthorised', { status: 401 });

  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
    auth: { persistSession: false },
    global: { headers: { authorization: auth } },
  });
  const who = await db.auth.getUser();
  if (who.error || !who.data.user) return new Response('unauthorised', { status: 401 });

  let weekStart: string | null = null;
  try {
    const body = await req.json();
    if (typeof body?.week_start === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(body.week_start)) weekStart = body.week_start;
  } catch (_) {
    // no body: the latest finished week
  }

  const review = await db.rpc('get_weekly_review', weekStart ? { p_week_start: weekStart } : {});
  if (review.error) return new Response('review failed', { status: 400 });
  const findings = ((review.data as { findings?: Finding[] })?.findings ?? []) as Finding[];

  const outcome = await narrate(findings, openai);
  return Response.json(outcome);
});
