// Reads a forwarded money message. Pure: no network, no Deno APIs, tested with `node --test`.
// Only formats that have been seen for real are recognised; anything else is ignored rather than guessed at.
// Not yet supported (no examples): money received or sent to a person, BK-Bank, RNIT.

export interface Item {
  source: 'm_money' | 'bk' | 'rnit';
  amount: number;
  direction: 'in' | 'out';
  counterparty: string;
  /** ISO 8601 with Rwanda's offset. */
  detectedAt: string;
  /** Stable for one real transaction, so the same message twice is one item. */
  fingerprint: string;
  /** What the sender says was left afterwards. On the last item only, once the fee has gone too. */
  balance?: number;
}

export type Parsed = { items: Item[] } | { ignored: 'failed' | 'unrecognised' };

export const MAX_LENGTH = 2000;

const AMOUNT = '([0-9][0-9,]*)';

// M-Money, a completed payment taken by a merchant.
const COMPLETED = new RegExp(
  `A transaction of ${AMOUNT} RWF by (.+?) was completed at (\\d{4}-\\d{2}-\\d{2}) (\\d{2}:\\d{2}:\\d{2})`,
  'i',
);

const toNumber = (s: string) => Number(s.replace(/,/g, ''));

export function parseMessage(text: string): Parsed {
  if (text.length > MAX_LENGTH) return { ignored: 'unrecognised' };
  const flat = text.replace(/\s+/g, ' ').trim();
  if (/\bfailed\b/i.test(flat)) return { ignored: 'failed' };

  const m = COMPLETED.exec(flat);
  const ft = /FT Id: ?([0-9]{6,30})/i.exec(flat);
  // Without the transaction id a repeat could not be told from a second payment.
  if (!m || !ft) return { ignored: 'unrecognised' };

  const amount = toNumber(m[1]);
  if (!Number.isSafeInteger(amount) || amount <= 0) return { ignored: 'unrecognised' };
  const detectedAt = `${m[3]}T${m[4]}+02:00`;
  if (Number.isNaN(Date.parse(detectedAt))) return { ignored: 'unrecognised' };

  const base = { source: 'm_money' as const, direction: 'out' as const, detectedAt };
  const items: Item[] = [{ ...base, amount, counterparty: m[2].slice(0, 60), fingerprint: `mm:ft:${ft[1]}` }];
  // The fee leaves the wallet too; without it the balance would drift.
  const fee = new RegExp(`Fee:? ${AMOUNT} RWF`, 'i').exec(flat);
  if (fee && toNumber(fee[1]) > 0) {
    items.push({ ...base, amount: toNumber(fee[1]), counterparty: 'M-Money fee', fingerprint: `mm:fee:${ft[1]}` });
  }
  const left = new RegExp(`Balance: ?${AMOUNT} RWF`, 'i').exec(flat);
  if (left && Number.isSafeInteger(toNumber(left[1]))) items[items.length - 1].balance = toNumber(left[1]);
  return { items };
}
