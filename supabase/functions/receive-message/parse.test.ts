import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseMessage } from './parse.ts';

// Made-up numbers in the wording M-Money uses.
const paid = (fee = '0', amount = '1,500') =>
  `*164*S*Y'ello, A transaction of ${amount} RWF by EXAMPLE SHOP LIMITED was completed at 2026-03-05 14:07:09. ` +
  `Balance:9,000 RWF. Fee ${fee} RWF. FT Id: 11112222333. ET Id: 44445555666.*RW#`;

test('a completed payment becomes one item going out, in Rwanda time', () => {
  assert.deepEqual(parseMessage(paid()), {
    items: [{
      source: 'm_money',
      amount: 1500,
      direction: 'out',
      counterparty: 'EXAMPLE SHOP LIMITED',
      detectedAt: '2026-03-05T14:07:09+02:00',
      fingerprint: 'mm:ft:11112222333',
      balance: 9000,
    }],
  });
});

test('a fee is its own item', () => {
  const r = parseMessage(paid('100'));
  assert.ok('items' in r);
  assert.deepEqual(r.items.map((i) => [i.amount, i.fingerprint]), [[1500, 'mm:ft:11112222333'], [100, 'mm:fee:11112222333']]);
});

test('the balance belongs to the fee when there is one', () => {
  const r = parseMessage(paid('100'));
  assert.ok('items' in r);
  assert.deepEqual(r.items.map((i) => i.balance), [undefined, 9000]);
});

test('a message without a balance still reads', () => {
  const r = parseMessage(paid().replace('Balance:9,000 RWF. ', ''));
  assert.ok('items' in r);
  assert.equal(r.items[0].balance, undefined);
});

test('line breaks from the phone do not matter', () => {
  assert.ok('items' in parseMessage(paid().replace(/ by /, '\nby ')));
});

test('a failed transaction is ignored', () => {
  const failed = "*143*R*Y'ello, the transaction with amount 300 RWF for EXAMPLE SHOP with message: failed at 2026-03-05 14:07:09 .";
  assert.deepEqual(parseMessage(failed), { ignored: 'failed' });
});

test('offers, one-time codes and tests are not guessed at', () => {
  for (const text of [
    'Yello! Inguzanyo wemerewe kuri MoKash yiyongereye kugeza kuri Rwf 18000.',
    'Your code is 123456. Do not share it.',
    'Test 500 RWF',
    '',
    paid().replace('FT Id: 11112222333.', ''),
    paid('0', '0'),
    paid() + 'x'.repeat(3000),
  ]) {
    assert.deepEqual(parseMessage(text), { ignored: 'unrecognised' }, text.slice(0, 40));
  }
});
