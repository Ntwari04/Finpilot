// Reads a forwarded money message. Pure: no network, no Deno APIs, tested with `node --test`.
// Only formats that have been seen for real are recognised; anything else is ignored rather than guessed at.
// Two close variants are accepted unseen: a BK "credited" (worded like "debited") and a card "PURCHASE".
// Not supported (no examples): RNIT.

export interface Item {
  source: 'm_money' | 'bk' | 'bk_card';
  amount: number;
  direction: 'in' | 'out';
  counterparty: string;
  /** ISO 8601 with Rwanda's offset. */
  detectedAt: string;
  /** Stable for one real transaction, so the same message twice is one item. The third part ties a fee to it. */
  fingerprint: string;
  /** What the sender says was left afterwards (for a card: credit still available). On the last item only. */
  balance?: number;
}

export type Parsed = { items: Item[] } | { ignored: 'failed' | 'card payment, record it as a transfer' | 'unrecognised' };

export const MAX_LENGTH = 2000;

// Digits grouped by commas ("1,500") or, on card alerts, by spaces ("50 000").
const AMOUNT = '([0-9][0-9,]*)';
const SPACED = '([0-9]{1,3}(?:[ ,]?[0-9]{3})*)';
const AT = '(\\d{4}-\\d{2}-\\d{2}) (\\d{2}:\\d{2}:\\d{2})';

const toNumber = (s: string) => Number(s.replace(/[ ,]/g, ''));
const re = (source: string) => new RegExp(source, 'i');

const ignored: Parsed = { ignored: 'unrecognised' };

type Base = Pick<Item, 'source' | 'direction' | 'detectedAt'>;

/** The transaction, then any charge on top of it, with the reported balance on whichever comes last. */
function build(
  base: Base,
  amount: number,
  counterparty: string,
  id: string,
  ref: string,
  fee: { amount: number; label: string },
  balance: string | undefined,
): Parsed {
  if (!Number.isSafeInteger(amount) || amount <= 0 || Number.isNaN(Date.parse(base.detectedAt))) return ignored;
  const items: Item[] = [{ ...base, amount, counterparty: counterparty.trim().slice(0, 60), fingerprint: `${id}:${ref}` }];
  // A charge leaves the account too; without it the balance would drift.
  if (Number.isSafeInteger(fee.amount) && fee.amount > 0) {
    items.push({
      ...base,
      direction: 'out',
      amount: fee.amount,
      counterparty: fee.label,
      fingerprint: `${id.split(':')[0]}:fee:${ref}`,
    });
  }
  if (balance !== undefined && Number.isSafeInteger(toNumber(balance))) items[items.length - 1].balance = toNumber(balance);
  return { items };
}

function mMoney(flat: string): Parsed | null {
  const fee = () => ({ amount: toNumber(re(`Fee:? ?${AMOUNT} ?RWF`).exec(flat)?.[1] ?? '0'), label: 'M-Money fee' });
  const balance = () => re(`Balance: ?${AMOUNT} ?RWF`).exec(flat)?.[1];
  const ft = re('FT Id: ?([0-9]{6,30})').exec(flat)?.[1];
  const stamp = (date: string, time: string) => `${date}T${time}+02:00`;
  const key = (date: string, time: string, amount: number) => `${(date + time).replace(/\D/g, '')}-${amount}`;

  let m = re(`A transaction of ${AMOUNT} RWF by (.+?) was completed at ${AT}`).exec(flat);
  // Without the transaction id a repeat could not be told from a second payment.
  if (m) {
    if (!ft) return ignored;
    return build({ source: 'm_money', direction: 'out', detectedAt: stamp(m[3], m[4]) }, toNumber(m[1]), m[2], 'mm:ft', ft, fee(), balance());
  }

  m = re(`You have received ${AMOUNT} RWF from (.+?)(?: \\([^)]*\\))? at ${AT}`).exec(flat);
  if (m) {
    if (!ft) return ignored;
    return build({ source: 'm_money', direction: 'in', detectedAt: stamp(m[3], m[4]) }, toNumber(m[1]), m[2], 'mm:ft', ft, fee(), balance());
  }

  // Money sent to a person carries no transaction id: the second and the amount identify it.
  m = re(`${AMOUNT} RWF transferred to (.+?)(?: \\([^)]*\\))? at ${AT}`).exec(flat);
  if (m) {
    const amount = toNumber(m[1]);
    return build({ source: 'm_money', direction: 'out', detectedAt: stamp(m[3], m[4]) }, amount, m[2], 'mm:tx', key(m[3], m[4], amount), fee(), balance());
  }

  // Kinyarwanda: "RWF n has been used to repay your loan". It carries the number of the money that paid for it.
  m = re(`RWF ?${AMOUNT} akoreshejwe mu ?kwishyura inguzanyo .*?${AT}.*?igikorwa: ?([0-9]{6,30})`).exec(flat);
  if (m) {
    return build({ source: 'm_money', direction: 'out', detectedAt: stamp(m[2], m[3]) }, toNumber(m[1]), 'Loan repayment', 'mm:loan', m[4], { amount: 0, label: '' }, undefined);
  }
  return null;
}

function bkAccount(flat: string): Parsed | null {
  const m = re(
    `your account \\*+\\d+ has been (debited|credited) RWF ?${AMOUNT}\\. Ref: ?([A-Z0-9]{8,30}) on (\\d{2})-(\\d{2})-(\\d{4}) (\\d{2}:\\d{2}:\\d{2})`,
  ).exec(flat);
  if (!m) return null;
  const [, verb, amount, ref, day, month, year, time] = m;
  const description = re('Txn Description: ?(.+?)\\. Txn Charge').exec(flat)?.[1] ?? 'BK';
  const charges = [...flat.matchAll(new RegExp(`(?:Txn|Notification) Charge: ?RWF ?${AMOUNT}`, 'gi'))]
    .reduce((sum, c) => sum + toNumber(c[1]), 0);
  return build(
    { source: 'bk', direction: verb.toLowerCase() === 'credited' ? 'in' : 'out', detectedAt: `${year}-${month}-${day}T${time}+02:00` },
    toNumber(amount),
    description,
    'bk:ref',
    ref,
    { amount: charges, label: 'BK charges' },
    re(`Available Balance: ?RWF ?${AMOUNT}`).exec(flat)?.[1],
  );
}

function bkCard(flat: string): Parsed | null {
  // Paying the card is money moving between the person's own accounts, never income.
  if (re(`RWF ?${SPACED} payment for \\*+\\d{4} has been received`).test(flat)) {
    return { ignored: 'card payment, record it as a transfer' };
  }
  const m = re(
    `RWF ?${SPACED} (WITHDRAWAL|PURCHASE) approved with \\*+\\d{4} at (.+?) on (\\d{2}:\\d{2}) (\\d{2})\\.(\\d{2})\\.(\\d{2})\\b`,
  ).exec(flat);
  if (!m) return null;
  const [, amount, kind, place, time, day, month, year] = m;
  const value = toNumber(amount);
  return build(
    { source: 'bk_card', direction: 'out', detectedAt: `20${year}-${month}-${day}T${time}:00+02:00` },
    value,
    `${kind.toUpperCase() === 'WITHDRAWAL' ? 'Cash withdrawal' : 'Card purchase'}, ${place}`,
    'bkc:tx',
    `20${year}${month}${day}${time.replace(':', '')}-${value}`,
    { amount: 0, label: '' },
    re(`Avail Bal RWF ?${SPACED}`).exec(flat)?.[1],
  );
}

export function parseMessage(text: string): Parsed {
  if (text.length > MAX_LENGTH) return ignored;
  const flat = text.replace(/\s+/g, ' ').trim();
  if (/\bfailed\b/i.test(flat)) return { ignored: 'failed' };
  return mMoney(flat) ?? bkAccount(flat) ?? bkCard(flat) ?? ignored;
}
