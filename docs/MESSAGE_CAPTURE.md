# Message capture (forwarded money messages)

An iPhone Shortcuts automation sends a money message to the `receive-message` function with the person's private key.
The function saves a **pending** item (migration 025). The message text is not stored or logged. Balances change only
when the person confirms the item.

## Status
- Tested locally end to end with made-up messages.
- **Live on the hosted project since 2026-12-31:** migration 025, `receive-message`, and `sms_detection` = `true`.
  Checked from outside: a request without a valid key is refused. No real message has been sent through it yet.
- Understood: completed M-Money payments to a merchant, and their fee. Failed payments are ignored.
- Not yet (no examples): money received, money sent to a person, BK-Bank, RNIT, pairing moves between own accounts.
- On the iPhone, the automation passes the text once `Shortcut Input` has **Type: Message** (seen 2026-12-31). As
  plain Text it arrives empty.

## Adding automatically (migration 026)
Off until the person picks an account under Settings, Message capture. A new payment then goes straight into that
account through the same confirmation a person would use. It still waits if it is older than the choice, matches a
hand-entered payment (same account, amount and direction, within a day), or the ledger refuses it. A mistake is
corrected by reversing the entry. The server cannot check who sent the text message, so limit the automation's sender
on the phone if Shortcuts allows it. BK has the database support but no message reader yet.

Live on the hosted project since 2026-12-31 (026 applied, `receive-message` redeployed).

## Balance check (migration 028)
The `Balance:` figure in an M-Money payment is kept with the item. The account page says whether it matches FinPilot,
and offers the usual balance check if not. It adjusts nothing by itself, and hides once later entries exist.
Live on the hosted project since 2027-01-01.

## What is read (migration 029)
| Sender | Read | Not read |
|---|---|---|
| M-Money | payment, money received, money sent, loan repayment (Kinyarwanda), fees | failed payments, offers |
| BK BANK | account debited; credited (assumed to be worded the same, not seen) | RNIT (no examples) |
| BKCardalert | withdrawal; purchase (assumed, not seen) | "payment received" (record it as a transfer), status notices |

Money arriving at BK always waits. An item also waits when a matching entry or transfer was already typed in.
A card alert reports available credit, so its balance check needs the card limit to be set.
The shortcut's filter should be `RWF`: `Balance:` misses the card alerts and the loan repayment.

## Going live on another project (ask first: this changes a hosted project)
1. `npx supabase db push`
2. `npx supabase functions deploy receive-message --no-verify-jwt`
3. In the SQL editor: `update public.feature_flags set enabled = true where name = 'sms_detection';`
4. Build the app again, then create a key under Settings, Message capture.

To switch it off for everyone, set the flag back to `false`. One person turns it off with "Turn off capture".
