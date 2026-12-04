import { test } from 'node:test';
import assert from 'node:assert/strict';
import { buildUserMessage, type Finding, minimise, narrate, type Provider, validate } from './review.ts';

const findings: Finding[] = [
  { kind: 'spending', label: 'actual', text: 'You spent RWF 52,000.', amount: 52000, evidence: { kind: 'entries', ids: ['a1', 'b2'], count: 9 } },
  { kind: 'biggest_expense', label: 'actual', text: 'Biggest was RWF 20,000 (Aline school fees) on Mon 1 Dec.', amount: 20000, evidence: { ids: ['c3'], count: 1 } },
  { kind: 'upcoming_income', label: 'forecast', text: 'x', amount: 70000, evidence: { count: 1 } },
  { kind: 'possible_duplicates', label: 'check', text: 'x', amount: null, evidence: { count: 2 } },
];
const small = minimise(findings);
const wrap = (...s: [string, string][]) => JSON.stringify({ sentences: s.map(([finding, text]) => ({ finding, text })) });
const bad = (raw: string, reason?: RegExp) => {
  const v = validate(raw, small);
  assert.equal(v.ok, false);
  if (reason && !v.ok) assert.match(v.reason, reason);
};

test('only kind, label, amount and count leave: no ids, text, names or dates', () => {
  const sent = buildUserMessage(small);
  for (const leak of ['a1', 'c3', 'Aline', 'school', 'Dec', 'You spent', 'ids', 'text']) assert.ok(!sent.includes(leak), leak);
  assert.deepEqual(small[0], { kind: 'spending', label: 'actual', amount: 52000, count: 9 });
});

test('a faithful answer is accepted, with grouped or plain figures', () => {
  const v = validate(wrap(['spending', 'You spent RWF 52,000 across 9 entries.'], ['biggest_expense', 'One expense was 20000.']), small);
  assert.equal(v.ok, true);
});

test('a figure that is not in that finding is rejected, even if it is in another', () => {
  bad(wrap(['spending', 'You spent RWF 20,000.']), /unsupported figure/);
  bad(wrap(['spending', 'You spent RWF 52,001.']), /unsupported figure/);
  bad(wrap(['spending', 'You spent 52,000 and saved 10%.']), /unsupported figure/);
});

test('a sentence about a finding that does not exist is rejected', () => {
  bad(wrap(['savings_tip', 'Save more.']), /unknown finding/);
});

test('a forecast must read as a forecast and never as received', () => {
  bad(wrap(['upcoming_income', 'You have RWF 70,000.']), /forecast/);
  bad(wrap(['upcoming_income', 'You already received RWF 70,000, expected today.']), /received/);
  assert.equal(validate(wrap(['upcoming_income', 'About RWF 70,000 is expected this week.']), small).ok, true);
});

test('a possible mistake must read as something to check', () => {
  bad(wrap(['possible_duplicates', 'You paid twice.']), /check/);
  assert.equal(validate(wrap(['possible_duplicates', 'Worth a check: 2 entries look alike.']), small).ok, true);
});

test('wrong shapes, extra keys, links and over-long text are rejected', () => {
  bad('not json', /JSON/);
  bad('[]');
  bad('{"sentences":[]}');
  bad('{"sentences":[{"finding":"spending","text":"a"}],"extra":1}');
  bad('{"sentences":[{"finding":"spending","text":"a","note":"b"}]}');
  bad('{"sentences":[{"finding":"spending"}]}');
  bad(wrap(['spending', 'See https://x.example for 52,000']), /link/);
  bad(wrap(['spending', 'x'.repeat(300)]), /length/);
});

test('narrate returns the model answer only when valid, otherwise falls back and never throws', async () => {
  const good: Provider = async () => wrap(['spending', 'You spent RWF 52,000.']);
  assert.equal((await narrate(findings, good)).source, 'model');
  const lying: Provider = async () => wrap(['spending', 'You spent RWF 99,000.']);
  assert.deepEqual(await narrate(findings, lying), { source: 'rules', reason: 'unsupported figure 99,000' });
  const down: Provider = async () => {
    throw new Error('boom');
  };
  assert.deepEqual(await narrate(findings, down), { source: 'rules', reason: 'provider failed' });
  let called = false;
  const spy: Provider = async () => {
    called = true;
    return '';
  };
  assert.deepEqual(await narrate([], spy), { source: 'rules', reason: 'no findings' });
  assert.equal(called, false);
});
