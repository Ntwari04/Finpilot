// The logic of the model layer for the weekly review. Pure functions, no network: the provider is passed in, so the tests
// use a fake. The model may only re-word findings the database already produced. Rules, enforced here and not by trust:
//   1. Only minimised data goes out: per finding its kind, label, amount and count. No ids, no text (finding text can
//      contain a person's own description of an entry), no names, no dates.
//   2. The answer must be JSON of one fixed shape.
//   3. Every sentence names the finding it is about, and that finding must exist.
//   4. Every number in a sentence must be one of that finding's own figures (amount or count), written plainly.
//   5. A forecast must read as a forecast and a possible mistake as something to check.
//   6. Anything else is rejected, and the caller falls back to the database's own sentences.

export type Label = 'actual' | 'forecast' | 'check' | 'uncertain';

export interface Finding {
  kind: string;
  label: Label;
  text?: string;
  amount: number | null;
  evidence?: { kind?: string; ids?: string[]; count?: number };
}

export interface MinimisedFinding {
  kind: string;
  label: Label;
  amount: number | null;
  count: number;
}

export interface Narrative {
  sentences: { finding: string; text: string }[];
}

export type Provider = (request: { system: string; user: string }) => Promise<string>;

export function minimise(findings: Finding[]): MinimisedFinding[] {
  return findings.map((f) => ({
    kind: String(f.kind),
    label: f.label,
    amount: typeof f.amount === 'number' ? f.amount : null,
    count: Number(f.evidence?.count ?? 0),
  }));
}

export const SYSTEM_PROMPT =
  "You re-word findings about one week of a person's money into short, calm, plain sentences. " +
  'Use only the findings given. Never add a figure, a name, advice or a guess. Never state a number that is not in the ' +
  'finding you are writing about. Forecasts are not money received: say "expected" or "scheduled". ' +
  'Possible mistakes are things to check. Reply with JSON only: {"sentences":[{"finding":"<kind>","text":"<sentence>"}]}';

export function buildUserMessage(findings: MinimisedFinding[]): string {
  return JSON.stringify({ findings });
}

const MAX_SENTENCES = 20;
const MAX_LENGTH = 220;

// Numbers a sentence may contain for a finding: its amount and its count, plain or grouped with commas.
function allowedNumbers(f: MinimisedFinding): Set<string> {
  const out = new Set<string>();
  for (const n of [f.amount, f.count]) {
    if (n === null || !Number.isFinite(n)) continue;
    out.add(String(n));
    out.add(n.toLocaleString('en-US'));
  }
  return out;
}

const NUMBER = /\d[\d,]*(?:\.\d+)?/g;

export type Validation = { ok: true; narrative: Narrative } | { ok: false; reason: string };

export function validate(raw: string, findings: MinimisedFinding[]): Validation {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (_) {
    return { ok: false, reason: 'not JSON' };
  }
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return { ok: false, reason: 'wrong shape' };
  const keys = Object.keys(parsed);
  if (keys.length !== 1 || keys[0] !== 'sentences') return { ok: false, reason: 'wrong shape' };
  const list = (parsed as { sentences: unknown }).sentences;
  if (!Array.isArray(list) || list.length === 0 || list.length > MAX_SENTENCES) return { ok: false, reason: 'wrong shape' };

  const byKind = new Map(findings.map((f) => [f.kind, f]));
  const sentences: { finding: string; text: string }[] = [];
  for (const item of list) {
    if (typeof item !== 'object' || item === null) return { ok: false, reason: 'wrong shape' };
    const { finding, text, ...rest } = item as Record<string, unknown>;
    if (Object.keys(rest).length > 0) return { ok: false, reason: 'wrong shape' };
    if (typeof finding !== 'string' || typeof text !== 'string') return { ok: false, reason: 'wrong shape' };
    const source = byKind.get(finding);
    if (!source) return { ok: false, reason: 'unknown finding' };
    const t = text.trim();
    if (t.length === 0 || t.length > MAX_LENGTH) return { ok: false, reason: 'bad length' };
    if (/https?:|www\.|@/i.test(t)) return { ok: false, reason: 'link or address' };
    const allowed = allowedNumbers(source);
    for (const n of t.match(NUMBER) ?? []) {
      if (!allowed.has(n.replace(/[.,]+$/, ''))) return { ok: false, reason: `unsupported figure ${n}` };
    }
    if (source.label === 'forecast' && !/\b(expected|scheduled|forecast|due|upcoming)\b/i.test(t)) {
      return { ok: false, reason: 'forecast not worded as a forecast' };
    }
    if (source.label === 'forecast' && /\b(received|earned|got paid|already)\b/i.test(t)) {
      return { ok: false, reason: 'forecast worded as received' };
    }
    if (source.label === 'check' && !/\b(check|worth|possible|may|might)\b/i.test(t)) {
      return { ok: false, reason: 'possible mistake not worded as a check' };
    }
    sentences.push({ finding, text: t });
  }
  return { ok: true, narrative: { sentences } };
}

export type Outcome =
  | { source: 'model'; narrative: Narrative }
  | { source: 'rules'; reason: string };

// Never throws: any provider failure or rejected answer means "use the database's own sentences".
export async function narrate(findings: Finding[], provider: Provider): Promise<Outcome> {
  const small = minimise(findings);
  if (small.length === 0) return { source: 'rules', reason: 'no findings' };
  let raw: string;
  try {
    raw = await provider({ system: SYSTEM_PROMPT, user: buildUserMessage(small) });
  } catch (_) {
    return { source: 'rules', reason: 'provider failed' };
  }
  const v = validate(raw, small);
  return v.ok ? { source: 'model', narrative: v.narrative } : { source: 'rules', reason: v.reason };
}
