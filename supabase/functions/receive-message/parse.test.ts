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

// The wording of real messages with made-up names, numbers and amounts.
const items = (text: string) => {
  const r = parseMessage(text);
  assert.ok('items' in r, JSON.stringify(r));
  return r.items.map((i) => [i.source, i.direction, i.amount, i.counterparty, i.detectedAt, i.fingerprint, i.balance]);
};
const when = '2026-03-05T14:07:09+02:00';

test('money received', () => {
  assert.deepEqual(items('You have received 900 RWF from Aline UWASE (*********123) at 2026-03-05 14:07:09. Balance:580 RWF. FT Id: 11112222444'), [
    ['m_money', 'in', 900, 'Aline UWASE', when, 'mm:ft:11112222444', 580],
  ]);
});

test('money sent to a person, with its fee', () => {
  assert.deepEqual(items('*165*S*500 RWF transferred to Aline UWASE (250700000000) at 2026-03-05 14:07:09 .Fee: 20RWF.Balance: 60RWF.Dial *182*1*3# and send money abroad *RW#'), [
    ['m_money', 'out', 500, 'Aline UWASE', when, 'mm:tx:20260305140709-500', undefined],
    ['m_money', 'out', 20, 'M-Money fee', when, 'mm:fee:20260305140709-500', 60],
  ]);
});

test('a loan repayment leaves the wallet', () => {
  assert.deepEqual(items("Y'ello.RWF 320 akoreshejwe mukwishyura inguzanyo yanyu kuri 2026-03-05 14:07:09.Nimero y'igikorwa:11112222444"), [
    ['m_money', 'out', 320, 'Loan repayment', when, 'mm:loan:11112222444', undefined],
  ]);
});

const bk = (verb: string, charge = '0') =>
  `Dear ALINE UWASE, your account ********1234 has been ${verb} RWF200. Ref: FTXX000000AAAA on 05-03-2026 14:07:09. ` +
  `Txn Description: Insufficient fund charges. Txn Charge: RWF${charge}. Notification Charge: RWF0. Available Balance: RWF1,518. For inquiries call BK: 250700000000`;

test('a BK debit and a credit', () => {
  assert.deepEqual(items(bk('debited')), [['bk', 'out', 200, 'Insufficient fund charges', when, 'bk:ref:FTXX000000AAAA', 1518]]);
  assert.deepEqual(items(bk('credited')).map((i) => i[1]), ['in']);
});

test('a BK charge is its own item', () => {
  assert.deepEqual(items(bk('debited', '50')).map((i) => [i[2], i[3], i[5], i[6]]), [
    [200, 'Insufficient fund charges', 'bk:ref:FTXX000000AAAA', undefined],
    [50, 'BK charges', 'bk:fee:FTXX000000AAAA', 1518],
  ]);
});

test('a card withdrawal, with spaces in the amounts', () => {
  assert.deepEqual(items('UWASE,RWF50 000 WITHDRAWAL approved with **1234 at BK EXAMPLE  Branch on 14:07 05.03.26.Avail Bal RWF91 900.Queries?Call +250700000000'), [
    ['bk_card', 'out', 50000, 'Cash withdrawal, BK EXAMPLE Branch', '2026-03-05T14:07:00+02:00', 'bkc:tx:202603051407-50000', 91900],
  ]);
});

test('paying the card is not income, and notices are ignored', () => {
  assert.deepEqual(parseMessage('UWASE,RWF200 000 payment for **1234 has been received, thank you. Avail Bal RWF227 900.Queries? Call +250700000000'), {
    ignored: 'card payment, record it as a transfer',
  });
  assert.deepEqual(parseMessage('UWASE, Your Credit Card Status has been changed to Active'), { ignored: 'unrecognised' });
});
